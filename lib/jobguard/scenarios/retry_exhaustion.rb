module JobGuard
  module Scenarios
    class RetryExhaustion < Base
      describe :retry_exhaustion, "S09", "Every attempt fails until the retry policy gives up"

      def self.fault_types
        %i[raise_always]
      end

      def self.fault_required?
        true
      end

      def default_outcome
        :failed
      end

      def faults(session)
        [build_fault(session, spec.fault, limit: nil)]
      end

      def execute(session)
        handle = deliver_and_settle(session)
        faults = session.journal.events("fault_triggered")
        require_known_error(faults)
        fired = faults.size
        attempts = session.attempts(handle)
        session.evidence.require("fault fired on every attempt", fired.positive? && fired == attempts.size, "#{fired} fault(s), #{attempts.size} attempt(s)")
        session.evidence.record("failed_attempts", attempts.count(&:failed?))
        require_policy(session, handle, attempts)
        verify_delivery(session, handle)
        require_worker_process(session)
      end

      private

      def require_policy(session, handle, attempts)
        return if attempts.size != 1 || spec.expected_attempts == 1 || !%i[failed discarded].include?(session.outcomes[handle.id])

        raise UnsupportedError,
              "#{spec.target.class_name} has no automatic retry for #{attempts.first.error_class}, so there is no retry policy to exhaust. " \
              "Add .expect_attempts(1) if that is intended"
      end
    end
  end
end
