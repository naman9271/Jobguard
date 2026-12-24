module JobGuard
  module Scenarios
    class TransactionRollback < Transactional
      describe :transaction_rollback, "S06", "Enqueue inside a transaction that rolls back"

      def default_outcome
        :not_enqueued
      end

      def validate!
        super
        return if spec.expected_outcome == :not_enqueued && spec.expected_attempts.nil?

        raise DefinitionError, "transaction_rollback expects the job never to be enqueued; it does not take expect_attempts or another expect_outcome"
      end

      def execute(session)
        record_policy(session)
        handle = in_transaction(session) { raise ::ActiveRecord::Rollback }
        handle ||= session.deliveries.last
        session.journal.append("transaction_rolled_back")
        appeared = appeared?(session, handle)
        session.outcomes[handle.id] = appeared ? leaked_outcome(session, handle) : :not_enqueued
        session.evidence.require("the worker stayed available during the window", session.supervisor.workers.all?(&:leader_alive?))
        session.evidence.violate("a job enqueued in a rolled back transaction still reached the queue") if appeared
      end

      def limitations
        ["Absence was observed for a limited window only; it does not prove the job can never appear."]
      end

      private

      def appeared?(session, handle)
        return true if session.evidence.facts["queued_before_transaction_end"]

        session.evidence.record("negative_window_seconds", session.config.negative_window_seconds)
        seen = session.pause(session.config.negative_window_seconds) { started?(session, handle) || session.observe(handle).state != :absent }
        seen ? true : false
      end

      def leaked_outcome(session, handle)
        session.settle(handle)
      end
    end
  end
end
