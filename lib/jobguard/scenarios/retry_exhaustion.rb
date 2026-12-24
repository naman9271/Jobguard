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
        fired = session.journal.events("fault_triggered").size
        attempts = session.attempts(handle)
        session.evidence.require("fault fired on every attempt", fired.positive? && fired == attempts.size, "#{fired} fault(s), #{attempts.size} attempt(s)")
        session.evidence.record("failed_attempts", attempts.count(&:failed?))
        verify_delivery(session, handle)
        require_worker_process(session)
      end
    end
  end
end
