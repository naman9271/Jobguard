module JobGuard
  module Scenarios
    class HardKill < Interruption
      describe :hard_kill, "S08", "The worker process dies without warning while it runs the job"

      def self.fault_types
        %i[kill_worker]
      end

      def default_outcome
        :any
      end

      def limitations
        ["A hard kill shows what happened once with this configuration. Backends may lose, fail or rerun the job."]
      end

      private

      def interrupt(session, held)
        worker = session.supervisor.kill_member(held.pid)
        gone = Deadline.after(5, label: "process exit").wait_until(interval: 0.02) do
          !worker.owns?(held.pid) && (held.pid != worker.pid || !worker.leader_alive?)
        end
        session.evidence.require("the worker process was killed", gone, gone ? nil : "the process survived SIGKILL")
        session.journal.append("worker_killed", worker_id: worker.id, killed_pid: held.pid, signal: "KILL")
        session.plan.release(session.plan.faults.first)
      end
    end
  end
end
