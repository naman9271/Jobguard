module JobGuard
  module Scenarios
    class WorkerInterrupt < Interruption
      describe :worker_interrupt, "S07", "A worker is asked to stop while it runs the job"

      def self.fault_types
        %i[terminate_worker]
      end

      private

      def interrupt(session, held)
        worker = session.supervisor.owner_of(held.pid)
        raise ProcessOwnershipError, "the process holding the checkpoint does not belong to this run" unless worker

        session.adapter.stop_worker!(worker, session, mode: :signal_only, deadline: session.deadline)
        session.journal.append("worker_signaled", worker_id: worker.id, signal: "TERM")
        fault = session.plan.faults.first
        session.plan.release(fault) if spec.fault.drain
        grace = Deadline.after(session.config.shutdown_timeout_seconds + session.config.teardown_timeout_seconds, label: "graceful shutdown")
        exited = session.supervisor.wait_exit(worker, grace)
        session.plan.release(fault)
        stopped = session.supervisor.report(worker, exited, false)
        session.journal.append("worker_stopped", worker_id: worker.id, exit_status: stopped.exit_status, signal: stopped.signal)
        session.evidence.record("worker_exit", stopped.to_h)
        session.evidence.require("the worker shut down after TERM", exited, exited ? nil : "it was still running after #{grace.seconds}s")
      end
    end
  end
end
