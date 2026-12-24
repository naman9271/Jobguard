module JobGuard
  module Scenarios
    class TransactionCommit < Transactional
      describe :transaction_commit, "S05", "Enqueue inside a transaction that commits"

      def execute(session)
        record_policy(session)
        handle = in_transaction(session) { nil }
        session.journal.append("transaction_committed")
        session.settle(handle)
        if @started_early
          session.evidence.violate("the worker started the job before the transaction committed")
        elsif session.evidence.facts["queued_before_transaction_end"]
          session.evidence.violate("the job was visible to workers before the transaction committed")
        end
        verify_delivery(session, handle)
        require_worker_process(session)
      end
    end
  end
end
