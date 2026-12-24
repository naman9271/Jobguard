module JobGuard
  module Scenarios
    class Interruption < Base
      def self.fault_required?
        true
      end

      def interrupts_worker?
        true
      end

      def verify_configuration!(config)
        return if config.allow_destructive_faults

        raise UnsupportedError, "#{id} stops a worker process and needs allow_destructive_faults = true"
      end

      def faults(session)
        [build_fault(session, spec.fault, hold_seconds: spec.timeout)]
      end

      def execute(session)
        handle = session.deliver
        held = wait_for_hold(session)
        return verify_delivery(session, handle) unless held

        interrupt(session, held)
        observe_recovery(session, handle)
        recover_manually(session, handle) if needs_manual_recovery?(session, handle)
        report(session, handle)
      end

      private

      def wait_for_hold(session)
        held = session.wait_for_event("fault_triggered") { |event| event["fault_id"] == "fault-1" }
        session.evidence.require("the job reached #{spec.fault.checkpoint}", !held.nil?, held ? nil : "the checkpoint was never reached")
        held
      end

      def restart_if_needed(session)
        session.restart_worker! if session.supervisor.workers.none?(&:leader_alive?)
      end

      def observe_recovery(session, handle)
        restart_if_needed(session)
        session.settle(handle)
        available = session.supervisor.workers.any?(&:leader_alive?)
        session.evidence.require("a worker was available to pick the job up again", available)
        session.evidence.record("outcome_after_interruption", session.outcomes[handle.id].to_s)
        session.evidence.record("recovery", session.attempts(handle).size > 1 ? "automatic" : "none")
      end

      def needs_manual_recovery?(session, handle)
        spec.recovery == :manual && %i[failed lost].include?(session.outcomes[handle.id])
      end

      def recover_manually(session, handle)
        label = session.adapter.recover!(handle, session)
        session.journal.append("manual_recovery", delivery_id: handle.id, mechanism: label.to_s)
        session.evidence.record("recovery", "manual: #{label}")
        session.limit("JobGuard ran a manual recovery step (#{label}); the backend did not recover the job by itself.")
        if label == :manual_reenqueue
          session.outcomes.delete(handle.id)
          session.settle(session.deliver)
        else
          before = session.attempts(handle).size
          session.pause([session.deadline.remaining, 0.1].max) { session.attempts(handle).size > before }
          session.reopen(handle)
          session.settle(handle)
        end
      end

      def report(session, handle)
        final = session.deliveries.last
        verify_delivery(session, final)
        require_attempt(session, handle) unless final.id == handle.id
        require_worker_process(session)
        return unless session.outcomes.value?(:lost)

        session.limit("The backend lost this job. A passing invariant here does not mean the work was done.")
      end
    end
  end
end
