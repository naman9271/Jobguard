module JobGuard
  module Scenarios
    class TransactionCommit < Transactional
      describe :transaction_commit, "S05", "Enqueue inside a transaction that commits"

      def execute(session)
        record_policy(session)
        handle = in_transaction(session) { nil }
        session.journal.append("transaction_committed")
        committed = session.journal.events("transaction_committed").last
        session.settle(handle)
        early = session.attempts(handle).select { |attempt| attempt.started_index < committed.index }
        session.evidence.violate("the worker started the job before the transaction committed") if early.any?
        if early.empty? && session.evidence.facts["queued_before_transaction_end"]
          session.evidence.violate("the job was visible to workers before the transaction committed")
        end
        verify_delivery(session, handle)
        require_worker_process(session)
      end
    end
  end
end
