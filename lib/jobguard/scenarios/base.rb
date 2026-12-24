module JobGuard
  module Scenarios
    class Base
      class << self
        attr_reader :id, :catalogue_id, :summary

        def describe(id, catalogue_id, summary)
          @id = id
          @catalogue_id = catalogue_id
          @summary = summary
        end

        def fault_types
          []
        end

        def fault_required?
          false
        end

        def several_faults?
          false
        end

        def repeatable?
          false
        end

        def takes_dependency?
          false
        end
      end

      attr_reader :spec

      def initialize(spec)
        @spec = spec
      end

      def id
        self.class.id
      end

      def catalogue_id
        self.class.catalogue_id
      end

      def worker_count
        1
      end

      def worker_concurrency
        1
      end

      def interrupts_worker?
        false
      end

      def follows_children?
        false
      end

      def mode(adapter)
        return "direct_replay" unless adapter.real_worker?

        interrupts_worker? ? "recovery_experiment" : "real_worker"
      end

      def default_outcome
        :completed
      end

      def validate!; end

      def verify_configuration!(_config); end

      def faults(session)
        return [] unless spec.fault

        [build_fault(session, spec.fault)]
      end

      def execute(_session)
        raise NotImplementedError
      end

      def limitations
        []
      end

      private

      def build_fault(session, definition, id: "fault-1", limit: 1, parties: nil, hold_seconds: nil)
        lifetime = spec.timeout + session.config.boot_timeout_seconds + session.config.teardown_timeout_seconds
        Faults::Fault.new(
          id: id, type: definition.type.to_s, checkpoint: definition.checkpoint, job_class: definition.job_class || spec.target.class_name,
          limit: limit, attempt: definition.attempt, error_class: definition.error_class, parties: parties,
          hold_seconds: hold_seconds, expires_at: (Time.now + lifetime).utc.iso8601, seconds: definition.seconds
        )
      end

      def require_known_error(faults)
        unknown = faults.find { |event| event["unknown_error"] }
        return unless unknown

        name = unknown_error_name(unknown)
        raise ConfigurationError, "the worker does not know #{name}; define it in a file your application loads"
      end

      def unknown_error_name(event)
        spec.faults.find { |fault| fault.checkpoint == event["checkpoint"] && fault.error_class }&.error_class
      end

      def require_dependency(session)
        fixture = session.dependency
        session.evidence.record("requests", fixture.requests.size)
        session.evidence.record("accepted_requests", fixture.accepted_requests)
        session.evidence.record("accepted_effects", fixture.accepted_effects)
        session.evidence.require("the job called the local dependency", fixture.requests.any?, "#{fixture.requests.size} request(s)")
        return unless fixture.planned_failures.positive?

        served = fixture.failed_requests
        session.evidence.require("every planned failure was served", served >= fixture.planned_failures, "#{served} of #{fixture.planned_failures}")
      end

      def deliver_and_settle(session)
        handle = session.deliver
        session.settle(handle)
        handle
      end

      def require_attempt(session, handle)
        attempts = session.attempts(handle)
        session.evidence.require("delivery #{handle.ordinal} was picked up", attempts.any?, "#{attempts.size} attempt(s) observed")
      end

      def require_settled(session, handle)
        outcome = session.outcomes.fetch(handle.id, :unresolved)
        session.evidence.require("delivery #{handle.ordinal} reached a final state", outcome != :unresolved, "job outcome: #{outcome}")
      end

      def check_outcome(session, handle)
        expected = spec.expected_outcome
        return if expected == :any

        actual = session.outcomes.fetch(handle.id, :unresolved)
        return if actual == expected || %i[unresolved missing].include?(actual)

        session.evidence.violate("delivery #{handle.ordinal} ended as #{actual}, expected #{expected}")
      end

      def check_attempt_count(session, handle)
        return unless spec.expected_attempts

        actual = session.attempts(handle).size
        return if actual == spec.expected_attempts

        session.evidence.violate("delivery #{handle.ordinal} was attempted #{actual} time(s), expected #{spec.expected_attempts}")
      end

      def verify_delivery(session, handle)
        require_attempt(session, handle)
        require_settled(session, handle)
        check_outcome(session, handle)
        check_attempt_count(session, handle)
      end

      def require_worker_process(session)
        pids = session.attempts.map(&:pid)
        return if pids.empty? || !session.adapter.real_worker?

        separate = pids.none?(Process.pid)
        session.evidence.require("attempts ran outside the runner process", separate, "#{pids.uniq.size} worker process(es) observed")
      end
    end
  end
end
