require "fileutils"
require "json"
require "timeout"

module JobGuard
  class Session
    attr_accessor :workflow_report
    attr_reader :run_id, :config, :spec, :adapter, :supervisor, :manifest, :journal, :plan, :evidence, :deliveries,
                :limitations, :outcomes, :child_outcomes, :dependency, :deadline, :run_dir

    def initialize(run_id:, config:, spec:, adapter:)
      @run_id = run_id
      @config = config
      @spec = spec
      @adapter = adapter
      @evidence = Evidence.new
      @deliveries = []
      @outcomes = {}
      @limitations = []
      @supervisor = Infrastructure::WorkerSupervisor.new
      @extra_env = {}
      @worker_sequence = 0
      @backend_retries = {}
      @child_outcomes = {}
    end

    def target
      spec.target
    end

    def requested_queue
      "jobguard_#{run_id.delete("-")}"
    end

    def queue_name
      @queue_name ||= target.resolved_queue(requested_queue)
    end

    def prepare!
      create_run_directory
      @endpoints = preflight.endpoints if adapter.real_worker?
      @manifest = Infrastructure::ResourceManifest.new(
        File.join(run_dir, Infrastructure::ResourceManifest::FILE_NAME), run_id: run_id, adapter: adapter.name
      )
      @journal = Infrastructure::EventJournal.create(File.join(run_dir, "journal.jsonl"), run_id: run_id)
      @plan = Faults::Plan.new(run_id: run_id, directory: run_dir, faults: spec.scenario.faults(self))
      plan.write(File.join(run_dir, "plan.json"))
      manifest.register(:queue, queue_name) { clear_queue } if adapter.real_worker?
      start_dependency if spec.dependency
    end

    def unlock
      @run_lock&.release
    end

    def begin_deadline!
      @deadline = Deadline.after(spec.timeout, label: "scenario #{spec.scenario.id}")
    end

    def boot_workers!
      return unless adapter.real_worker?

      write_worker_settings
      boot_deadline = Deadline.after(config.boot_timeout_seconds, label: "worker boot")
      workers = Array.new(spec.scenario.worker_count) { adapter.start_worker!(self) }
      workers.each { |worker| adapter.wait_ready!(worker, self, deadline: boot_deadline) }
    end

    def restart_worker!
      worker = adapter.start_worker!(self)
      adapter.wait_ready!(worker, self, deadline: Deadline.after(config.boot_timeout_seconds, label: "worker restart"))
    end

    def launch_worker
      @worker_sequence += 1
      id = "worker-#{@worker_sequence}"
      worker = supervisor.start(
        id: id, argv: [RbConfig.ruby, File.expand_path("worker/entry.rb", __dir__)], env: worker_environment(id), chdir: config.app_path
      )
      manifest.register(:process_group, worker.pgid) { stop_worker(worker) if worker.alive? }
      worker
    end

    def worker_concurrency
      spec.scenario.worker_concurrency
    end

    def deliver
      handle = bounded { adapter.enqueue!(target, self, ordinal: deliveries.size + 1) }
      journal.append("enqueued", delivery_id: handle.id, backend_id: handle.backend_id, ordinal: handle.ordinal)
      @deliveries << handle
      handle
    end

    def bounded(&)
      return yield unless deadline

      deadline.check!
      Timeout.timeout([deadline.remaining, 0.001].max, &)
    rescue Timeout::Error
      deadline&.check!
      raise
    end

    def attempt_log
      events = journal.events
      return @attempt_log if @attempt_log && @attempt_log.events.size == events.size

      @attempt_log = AttemptLog.new(events)
    end

    def children
      return [] unless journal

      Children.list(journal.events, deliveries)
    end

    def owned_jobs
      deliveries + children
    end

    def children_settled?(within: deadline)
      quiet_since = nil
      settled = within.wait_until(interval: config.poll_interval_seconds) do
        verify_run!
        settle_pending_children
        if children.all? { |child| child_outcomes.key?(child.id) }
          quiet_since ||= Deadline::MONOTONIC.call
          Deadline::MONOTONIC.call - quiet_since >= config.settle_seconds
        else
          quiet_since = nil
          false
        end
      end
      settled ? true : false
    end

    def attempts(handle = nil)
      return attempt_log.attempts(handle.id) if handle

      ids = deliveries.map(&:id)
      attempt_log.attempts.select { |attempt| ids.include?(attempt.delivery_id) }
    end

    def settle(handle, within: deadline)
      outcome = within.wait_until(interval: config.poll_interval_seconds) do
        verify_run!
        settlement.outcome(handle)
      end
      @outcomes[handle.id] = outcome || :unresolved
    end

    def reopen(handle)
      @outcomes.delete(handle.id)
      @settlement = nil
      handle
    end

    def wait_for_event(type, within: deadline, &condition)
      within.wait_until(interval: config.poll_interval_seconds) do
        verify_run!
        journal.events(type).find { |event| condition.nil? || condition.call(event) }
      end
    end

    def note_backend_retry(handle, mechanism)
      failed = attempts(handle).select(&:failed?).last
      return if failed.nil? || @backend_retries[handle.id] == failed.id

      @backend_retries[handle.id] = failed.id
      journal.append("retry_observed", delivery_id: handle.id, mechanism: mechanism, failed_attempt_id: failed.id)
    end

    def pause(seconds)
      Deadline.after(seconds, label: "observation window").wait_until(interval: config.poll_interval_seconds) { yield if block_given? }
    end

    def observe(handle)
      Infrastructure::QueryCache.clear
      adapter.observe(handle, self)
    end

    def observe_from_another_connection(handle)
      Thread.new do
        Thread.current.report_on_exception = false
        with_released_connections { observe(handle) }
      end.value
    end

    def job_outcome
      values = outcomes.values.uniq
      return nil if values.empty?

      values.size == 1 ? values.first : :mixed
    end

    def observations
      Observations.new(run_id: run_id, attempts: attempts, deliveries: deliveries, job_outcome: job_outcome, dependency: dependency)
    end

    def limit(message)
      @limitations << message unless @limitations.include?(message)
    end

    def teardown_deadline
      Deadline.after(config.teardown_timeout_seconds, label: "teardown")
    end

    def log_excerpt(worker)
      return ". Use --diagnostics or config.diagnostics = true to see a redacted worker log excerpt" unless config.diagnostics

      ". Worker log: #{Redactor.scrub(worker.log_tail(1500), limit: 1500)}"
    end

    def verify_run!
      journal.verify_size!
      ensure_workers_alive! unless spec.scenario.interrupts_worker?
    end

    def ensure_workers_alive!
      dead = supervisor.workers.find { |worker| !worker.leader_alive? }
      return unless dead

      raise WorkerBootError, "worker #{dead.id} exited while the scenario was running#{log_excerpt(dead)}"
    end

    private

    def create_run_directory
      @run_dir = File.join(config.artifacts_path, "runs", run_id)
      FileUtils.mkdir_p(File.dirname(run_dir))
      Dir.mkdir(run_dir, 0o700)
      @run_lock = Infrastructure::RunLock.new(run_dir)
    end

    def preflight
      Infrastructure::Preflight.new(config: config, adapter: adapter)
    end

    def clear_queue
      raise OwnershipError, "the Redis or database settings changed during the run, so its queue was not cleared" unless preflight.endpoints == @endpoints

      adapter.cleanup!(self)
    end

    def settle_pending_children
      pending = children.reject { |child| child_outcomes.key?(child.id) }
      pending.each do |child|
        outcome = settlement.outcome(child)
        next if outcome.nil? || (outcome == :missing && attempt_log.attempts(child.parent_id).any?(&:running?))

        child_outcomes[child.id] = outcome
      end
    end

    def stop_worker(worker)
      report = supervisor.stop(worker, deadline: teardown_deadline)
      journal.append("worker_stopped", worker_id: worker.id, exit_status: report.exit_status, signal: report.signal)
      report
    end

    def settlement
      @settlement ||= Settlement.new(self)
    end

    def start_dependency
      settings = spec.dependency
      @dependency = Infrastructure::HttpFixture.new(**settings.slice(:plan, :timeout_hold, :slow_by)) do |request|
        journal.append("dependency_request", name: settings.fetch(:name), **request.to_h.transform_keys(&:to_sym))
      end.start
      manifest.register(:http_fixture, dependency.port) { dependency.stop }
      @extra_env[settings.fetch(:env)] = dependency.url
    end

    def write_worker_settings
      settings = adapter.worker_settings(self).merge(
        "adapter" => adapter.name, "app_root" => config.app_path, "runner_pid" => Process.pid, "seed" => config.seed,
        "library" => Adapters.library(adapter.name), "allowed_hosts" => config.allowed_hosts,
        "owner" => preflight.owner, "endpoints" => @endpoints, "follow_children" => spec.scenario.follows_children?
      )
      Infrastructure::AtomicFile.write(File.join(run_dir, "worker.json"), JSON.generate(settings))
    end

    def worker_environment(id)
      config.worker_env.merge(@extra_env).merge(
        "RAILS_ENV" => "test", "RACK_ENV" => "test", Infrastructure::Preflight::MARKER => "1",
        "JOBGUARD_RUN_ID" => run_id, "JOBGUARD_RUN_DIR" => run_dir, "JOBGUARD_WORKER_ID" => id,
        "JOBGUARD_ADAPTER" => adapter.name
      )
    end

    def with_released_connections
      yield
    ensure
      ::ActiveRecord::Base.connection_handler.clear_active_connections!(:all) if defined?(::ActiveRecord::Base)
    end
  end
end
