module JobGuard
  module Scenarios
    class WorkerInterrupt < Interruption
      describe :worker_interrupt, "S07", "A worker is asked to stop while it runs the job"

      def self.fault_types
        %i[terminate_worker]
      end

      def self.takes_dependency?
        true
      end

      def execute(session)
        super
        require_dependency(session) if spec.dependency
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
        record_exit(session, worker, exited ? held.pid : nil)
        session.evidence.require("the worker shut down after TERM", exited, exited ? nil : "it was still running after #{grace.seconds}s")
      end

      def record_exit(session, worker, gone_pid)
        stopped = session.supervisor.report(worker, !gone_pid.nil?, false)
        session.journal.append("worker_stopped", worker_id: worker.id, exit_status: stopped.exit_status, signal: stopped.signal, gone_pid: gone_pid)
        session.evidence.record("worker_exit", stopped.to_h)
      end
    end
  end
end
