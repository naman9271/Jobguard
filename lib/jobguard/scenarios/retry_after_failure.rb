module JobGuard
  module Scenarios
    class RetryAfterFailure < Base
      describe :retry_after_failure, "S03", "One injected exception followed by the job's own automatic retry"

      def self.fault_types
        %i[raise_once]
      end

      def self.fault_required?
        true
      end

      def execute(session)
        handle = deliver_and_settle(session)
        failed = require_fault(session, handle)
        require_retry(session, handle, failed) if failed
        verify_delivery(session, handle)
        require_worker_process(session)
      end

      private

      def require_fault(session, handle)
        fired = session.journal.events("fault_triggered").first
        require_known_error([fired].compact)
        checkpoint = spec.fault.checkpoint
        return unless session.evidence.require("fault fired at #{checkpoint}", !fired.nil?, fired ? nil : "the worker never reached this checkpoint")

        failed = session.attempts(handle).find { |attempt| attempt.id == fired["attempt_id"] }
        proven = session.evidence.require("the attempt failed because of the fault", failed&.failed?,
                                          failed&.failed? ? failed.error_class : "the job swallowed the injected error")
        failed if proven
      end

      def require_retry(session, handle, failed)
        later = session.attempts(handle).select { |attempt| attempt.started_index > failed.ended_index }
        if later.empty? && %i[failed discarded].include?(session.outcomes[handle.id])
          raise UnsupportedError,
                "#{spec.target.class_name} has no automatic retry for #{failed.error_class}: the job ended as #{session.outcomes[handle.id]} right after it"
        end

        mechanism = mechanism_for(session, handle, failed, later)
        session.evidence.record("retry_mechanism", mechanism)
        session.evidence.require("the queue retried the same delivery", later.any?, later.any? ? "retried by #{mechanism}" : "no retry was observed in time")
      end

      def mechanism_for(session, handle, failed, later)
        event = session.attempt_log.for_delivery("retry_observed", handle.id).find { |item| item.index > failed.started_index }
        return event["mechanism"] if event

        later.any? ? session.adapter.name : nil
      end
    end
  end
end
