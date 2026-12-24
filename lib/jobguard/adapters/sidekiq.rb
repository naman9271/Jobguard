require "json"

module JobGuard
  module Adapters
    class Sidekiq < Base
      MINIMUM_VERSION = "7.3.0".freeze
      TESTED_VERSIONS = %w[7.3.10 8.1.8].freeze
      ADAPTER_CLASSES = %w[ActiveJob::QueueAdapters::SidekiqAdapter].freeze
      MINIMUM_SHUTDOWN_TIMEOUT = 3

      class ServerMiddleware
        def initialize(runtime)
          @runtime = runtime
        end

        def call(_instance, job, _queue, &)
          return yield if job["wrapped"]

          @runtime.track(
            delivery_id: job["jid"], job_class: job["class"],
            execution: job["retry_count"] ? job["retry_count"] + 2 : 1, backend_id: job["jid"], &
          )
        end
      end

      module ScheduledPush
        def enqueue_jobs(...)
          Worker::Lineage.quietly { super }
        end
      end

      class ClientMiddleware
        def initialize(queue, lineage = nil, observer = nil)
          @queue = queue
          @lineage = lineage
          @observer = observer
        end

        def call(_job_class, job, _queue, _pool, &)
          return keep_retries(job, &) if job["wrapped"] || @lineage.nil?

          @lineage.native(job) { keep_retries(job, &) }
        end

        private

        def keep_retries(job)
          if job["retry_queue"] && job["retry_queue"] != @queue && job["queue"] == @queue
            @observer&.call(job["retry_queue"])
            job["retry_queue"] = @queue
          end
          yield
        end
      end

      def name
        "sidekiq"
      end

      def capabilities
        verify_installed!
        @capabilities ||= Capabilities.new(
          adapter: :sidekiq, version: ::Sidekiq::VERSION, edition: "oss", tested_versions: TESTED_VERSIONS,
          features: { native_jobs: true, automatic_recovery_after_kill: false }
        ) do |entry|
          entry.support(:baseline, :duplicate_replay, :retry_after_failure, :concurrent_replay, :retry_exhaustion, :dependency_failure,
                        :fault_injection, :workflow)
          entry.support(:transaction_commit, :transaction_rollback, note: "result depends on enqueue_after_transaction_commit")
          entry.support(:worker_interrupt, note: "unfinished jobs are pushed back to Redis when the shutdown timeout ends")
          entry.support(:hard_kill, note: "basic fetch can lose the job that was running when the process died")
        end
      end

      def verify_installed!
        require "sidekiq"
        require "sidekiq/api"
        verify_minimum!("sidekiq", ::Sidekiq::VERSION, MINIMUM_VERSION)
        raise PreflightError, "Sidekiq Pro and Enterprise change delivery behaviour and are not supported by this adapter" if commercial?

        "sidekiq #{::Sidekiq::VERSION}"
      rescue LoadError
        raise PreflightError, "the sidekiq gem is not available in this bundle"
      end

      def verify_backend_mode!(target)
        if defined?(::Sidekiq::Testing) && ::Sidekiq::Testing.enabled?
          mode = ::Sidekiq::Testing.inline? ? "inline" : "fake"
          raise PreflightError, "Sidekiq is in #{mode} testing mode, so jobs never reach Redis. Turn that mode off for this run"
        end

        verify_active_job_adapter!(target, ADAPTER_CLASSES, "Sidekiq") if defined?(::ActiveJob::Base)
        "real Redis delivery"
      end

      def verify_target!(target)
        raise UnsupportedError, "the sidekiq adapter cannot run #{target.kind}" unless %i[active_job sidekiq_job].include?(target.kind)
        return unless target.job_class.respond_to?(:get_sidekiq_options) && target.job_class.get_sidekiq_options["pool"]

        raise UnsupportedError, "#{target.class_name} has its own Redis pool, and JobGuard can only verify the default one"
      end

      def stores
        [Infrastructure::RedisStore.new]
      end

      def queue_store
        "redis"
      end

      def worker_settings(session)
        {
          "queue" => session.queue_name, "concurrency" => session.worker_concurrency,
          "shutdown_timeout" => [session.config.shutdown_timeout_seconds.ceil, MINIMUM_SHUTDOWN_TIMEOUT].max, "scheduler_interval" => 1
        }
      end

      def run_worker(runtime, settings)
        require "sidekiq/cli"
        ::Sidekiq.configure_server do |config|
          config.server_middleware { |chain| chain.prepend(ServerMiddleware, runtime) }
          config.on(:startup) do
            lineage = verify_worker!(runtime, settings)
            ::Sidekiq::Scheduled::Enq.prepend(ScheduledPush)
            restrict_queues!(config, settings.fetch("queue"))
            config.client_middleware { |chain| chain.add(ClientMiddleware, settings.fetch("queue"), lineage) }
            config[:poll_interval_average] = settings.fetch("scheduler_interval")
            runtime.ready!(pid: Process.pid)
          end
        end
        cli = ::Sidekiq::CLI.instance
        cli.parse(worker_arguments(settings))
        cli.run
      end

      def enqueue!(target, session, ordinal:)
        requested = []
        observer = proc { |queue| requested << queue }
        ::Sidekiq.default_configuration.client_middleware { |chain| chain.add(ClientMiddleware, session.queue_name, nil, observer) }
        super
      ensure
        ::Sidekiq.default_configuration.client_middleware { |chain| chain.remove(ClientMiddleware) }
        session.evidence.record("retry_queue", "#{requested.first}, followed on the queue of the run") if requested.any?
      end

      def observe(handle, _session)
        return Observation.of(:pending) if ::Sidekiq::Queue.all.any? { |queue| find(queue, handle) }
        return Observation.of(:scheduled) if find(::Sidekiq::ScheduledSet.new, handle)
        return Observation.of(:retrying, "sidekiq") if find(::Sidekiq::RetrySet.new, handle)
        return Observation.of(:failed, "dead set") if find(::Sidekiq::DeadSet.new, handle)

        Observation.of(:absent)
      end

      def recover!(handle, _session)
        entry = find(::Sidekiq::DeadSet.new, handle) || find(::Sidekiq::RetrySet.new, handle)
        return :manual_reenqueue unless entry

        entry.retry
        "sidekiq dead set retry"
      end

      def cleanup!(session)
        ::Sidekiq::Queue.new(session.queue_name).clear
        stores = [::Sidekiq::ScheduledSet.new, ::Sidekiq::RetrySet.new, ::Sidekiq::DeadSet.new]
        ids = session.owned_jobs.to_h { |job| [job.id, true] }
        stores.concat(::Sidekiq::Queue.all) if ids.any?
        stores.each do |store|
          store.select { |entry| entry.queue == session.queue_name || job_ids(entry).any? { |id| ids.key?(id) } }.each(&:delete)
        end
      end

      private

      def commercial?
        (::Sidekiq.respond_to?(:pro?) && ::Sidekiq.pro?) || (::Sidekiq.respond_to?(:ent?) && ::Sidekiq.ent?)
      end

      def worker_arguments(settings)
        path = File.join(ENV.fetch("JOBGUARD_RUN_DIR"), "sidekiq.yml")
        Infrastructure::AtomicFile.write(path, "---\n{}\n") unless File.exist?(path)
        [
          "-r", settings.fetch("app_root"), "-e", "test", "-C", path, "-q", settings.fetch("queue"),
          "-c", settings.fetch("concurrency").to_s, "-t", settings.fetch("shutdown_timeout").to_s
        ]
      end

      def find(set, handle)
        set.find { |entry| matches?(entry, handle) }
      end

      def matches?(entry, handle)
        job_ids(entry).include?(handle.id)
      end

      def job_ids(entry)
        payload = Array(entry["args"]).first if entry["wrapped"]
        [entry.jid, (payload["job_id"] if payload.is_a?(Hash))].compact
      end

      def restrict_queues!(config, queue)
        config.capsules.delete_if { |name, _| name != "default" }
        config.queues = [queue]
        found = config.capsules.values.flat_map(&:queues).uniq
        raise PreflightError, "the worker would also read the queues #{(found - [queue]).join(", ")}" unless found == [queue]
      end
    end
  end
end
