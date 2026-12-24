require "fileutils"
require "securerandom"
require "time"

module JobGuard
  class Runner
    TIMELINE_LIMIT = 200
    TIMELINE_FIELDS = %w[ordinal checkpoint fault mechanism error_class exit_status signal worker_id].freeze

    def self.generate_run_id
      "#{Time.now.utc.strftime("%Y%m%d%H%M%S")}-#{SecureRandom.hex(5)}"
    end

    def self.environment(queue_store)
      {
        "ruby" => RUBY_VERSION, "platform" => RUBY_PLATFORM,
        "rails" => defined?(::Rails::VERSION::STRING) ? ::Rails::VERSION::STRING : nil, "queue_store" => queue_store
      }
    end

    attr_reader :lifecycle

    def initialize(spec, config:, adapter: nil)
      @spec = spec
      @config = config
      @adapter = adapter || Adapters.fetch(spec.adapter_name)
      @run_id = self.class.generate_run_id
      @lifecycle = Lifecycle.new
      @errors = []
      @assertions = []
      @unsupported = false
      @inconclusive = false
      @environment_verified = false
      @timeline = []
      @attempts = 0
    end

    def call
      @started_at = Time.now.utc
      @started = Deadline::MONOTONIC.call
      @session = Session.new(run_id: @run_id, config: @config, spec: @spec, adapter: @adapter)
      begin
        capture { perform }
      ensure
        clean_up
      end
      publish(build_result)
    end

    private

    def perform
      preflight
      lifecycle.advance(:validated)
      @session.prepare!
      @session.boot_workers!
      lifecycle.advance(:ready)
      @session.begin_deadline!
      lifecycle.advance(:running)
      capture { @spec.scenario.execute(@session) }
      lifecycle.advance(:evaluating)
      evaluate if @errors.empty? && !@unsupported
    end

    def preflight
      Infrastructure::Preflight.verify_environment!
      Infrastructure::Preflight.verify_opt_in!
      @environment_verified = true
      @adapter.preflight!(PreflightContext.new(config: @config, target: @spec.target))
      capability = @adapter.capabilities[@spec.scenario.id]
      raise UnsupportedError, "#{@adapter.name} does not support #{@spec.scenario.id}: #{capability.note}" unless capability.supported?

      @spec.scenario.verify_configuration!(@config)
      note_untested_version
    end

    PreflightContext = Data.define(:config, :target)

    def note_untested_version
      capabilities = @adapter.capabilities
      return if capabilities.tested_versions.empty? || capabilities.tested_version?

      tested = capabilities.tested_versions.join(", ")
      @session.limit("#{@adapter.name} #{capabilities.version} is not one of the versions JobGuard is tested with (#{tested}).")
    end

    def evaluate
      @session.journal.verify_size!
      observations = @session.observations
      @spec.probes.each do |probe|
        Infrastructure::QueryCache.clear
        assertion = probe.evaluate(observations, timeout: [@spec.timeout, 30].min)
        @session.journal.append("probe_observed", passed: assertion.passed?)
        @assertions << assertion
      end
    end

    def capture
      yield
    rescue UnsupportedError => e
      @unsupported = true
      record(e)
    rescue InconclusiveError => e
      @inconclusive = true
      record(e)
    rescue *FATAL
      raise
    rescue Exception => e
      record(e)
    end

    def record(error)
      category = error.is_a?(Error) ? error.category : "infrastructure"
      @errors << { "category" => category }.merge(Redactor.error(error))
    end

    def clean_up
      lifecycle.advance(:cleaning)
      Infrastructure::QueryCache.clear
      failures = @session.manifest ? @session.manifest.release_all : []
      failures += verify_teardown
      failures << close_run_directory(keep: failures.any?)
      failures.compact!
      failures.each { |failure| record(failure) }
      @cleanup_complete = failures.empty?
    end

    def verify_teardown
      @session.supervisor.workers.each(&:close)
      @session.supervisor.workers.select(&:alive?).map { |worker| CleanupError.new("worker #{worker.id} still has running processes") }
    end

    def close_run_directory(keep:)
      return unless @session.run_dir && File.directory?(@session.run_dir)

      @session.journal&.append("cleanup_completed") unless keep
      record_events(@session.journal ? @session.journal.events : [])
      FileUtils.remove_entry(@session.run_dir) unless keep || @config.diagnostics
      nil
    rescue StandardError => e
      CleanupError.new("could not remove the run directory: #{e.class}")
    end

    def record_events(events)
      delivered = @session.deliveries.map(&:id)
      @attempts = events.count { |event| event.type == "attempt_started" && delivered.include?(event["delivery_id"]) }
      @timeline = timeline(events)
      return if events.size <= TIMELINE_LIMIT

      @session.limit("The timeline shows the first #{TIMELINE_LIMIT} of #{events.size} events.")
    end

    def timeline(events)
      attempts = {}
      deliveries = @session.deliveries.to_h { |handle| [handle.id, handle.ordinal] }
      events.first(TIMELINE_LIMIT).map do |event|
        attempts[event["attempt_id"]] ||= attempts.size + 1 if event["attempt_id"]
        {
          "event" => event.type, "at_ms" => ((Time.iso8601(event.at) - @started_at) * 1000).round, "source" => event.source,
          "delivery" => deliveries[event["delivery_id"]], "attempt" => attempts[event["attempt_id"]]
        }.merge(event.data.slice(*TIMELINE_FIELDS)).compact
      end
    end

    def status
      return Status::INFRASTRUCTURE_ERROR if hard_errors.any?
      return Status::UNSUPPORTED if @unsupported
      return Status::INCONCLUSIVE if @inconclusive || !@session.evidence.complete? || @assertions.empty?
      return Status::FAILED if @session.evidence.violations.any? || !@assertions.all?(&:passed?)

      Status::PASSED
    end

    def hard_errors
      @errors.reject { |error| %w[unsupported inconclusive].include?(error["category"]) }
    end

    def build_result
      final = status
      lifecycle.finish(final, cleanup_succeeded: @cleanup_complete)
      evidence = @session.evidence
      Result.new(
        run_id: @run_id, name: @spec.name, scenario: @spec.scenario.id.to_s, catalogue_id: @spec.scenario.catalogue_id,
        job_class: @spec.target.class_name, argument_count: @spec.target.argument_count, mode: @spec.scenario.mode(@adapter), adapter: adapter_details,
        environment: self.class.environment(@adapter.queue_store), configuration: @config.to_h, status: final, job_outcome: @session.job_outcome,
        expected_outcome: @spec.expected_outcome, optional: @spec.optional, seed: @config.seed,
        **timing,
        requirements: evidence.requirements, facts: evidence.facts, deliveries: @session.deliveries.size, attempts: @attempts,
        cleanup_complete: @cleanup_complete, assertions: @assertions, violations: evidence.violations,
        limitations: @spec.scenario.limitations + @session.limitations, errors: @errors, timeline: @timeline
      )
    end

    def timing
      {
        started_at: @started_at.iso8601(3), finished_at: Time.now.utc.iso8601(3),
        duration_ms: ((Deadline::MONOTONIC.call - @started) * 1000).round
      }
    end

    def adapter_details
      details = @adapter.capabilities
      { "name" => @adapter.name, "version" => details.version, "edition" => details.edition }
    rescue Error
      { "name" => @adapter.name, "version" => nil, "edition" => nil }
    end

    def publish(result)
      return result unless @config.write_reports && @environment_verified

      path = File.join(@config.artifacts_path, "#{@run_id}.json")
      result.report_path = path
      Infrastructure::AtomicFile.write(path, "#{Reporters::Json.render_one(result)}\n")
      result
    rescue SystemCallError, IOError => e
      result.report_path = nil
      failure = { "category" => "report", "class" => e.class.name, "message" => "the report could not be written to artifacts_dir" }
      result.with(status: Status::INFRASTRUCTURE_ERROR, errors: result.errors + [failure])
    end
  end
end
