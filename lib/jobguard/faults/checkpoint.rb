module JobGuard
  module Faults
    class Checkpoint
      POLL = 0.02

      def initialize(plan:, journal:)
        @plan = plan
        @journal = journal
      end

      def reach(name, attempt)
        text = Plan.checkpoint_name!(name)
        return if Plan::BUILT_IN_CHECKPOINTS.include?(text) && !@plan.targets?(text)

        @journal.append("checkpoint_reached", checkpoint: text, **identity(attempt))
        @plan.for(text, attempt).each { |fault| trigger(fault, attempt) }
        nil
      end

      private

      def trigger(fault, attempt)
        return meet(fault, attempt) if fault.type == "barrier"
        return unless @plan.claim(fault)

        error = error_for(fault)
        @journal.append("fault_triggered", fault: fault.type, fault_id: fault.id, checkpoint: fault.checkpoint, unknown_error: error.nil?, **identity(attempt))
        return hold(fault, attempt) if fault.hold?
        return delay(fault, attempt) if fault.type == "delay"

        raise error || InjectedFault, "JobGuard injected fault at #{fault.checkpoint}"
      end

      def error_for(fault)
        fault.error_class ? Object.const_get(fault.error_class) : InjectedFault
      rescue NameError
        nil
      end

      def delay(fault, attempt)
        sleep(fault.seconds)
        @journal.append("delay_finished", fault_id: fault.id, checkpoint: fault.checkpoint, **identity(attempt))
      end

      def hold(fault, attempt)
        released = Deadline.after(fault.hold_seconds, label: "fault hold").wait_until(interval: POLL) { @plan.released?(fault) }
        @journal.append(released ? "hold_released" : "hold_expired", fault_id: fault.id, **identity(attempt))
      end

      def meet(fault, attempt)
        return unless @plan.arrive(fault)

        @journal.append("barrier_arrived", fault_id: fault.id, checkpoint: fault.checkpoint, **identity(attempt))
        met = Deadline.after(fault.hold_seconds, label: "barrier").wait_until(interval: POLL) { @plan.everyone_arrived?(fault) }
        @journal.append(met ? "barrier_released" : "barrier_timeout", fault_id: fault.id, **identity(attempt))
      end

      def identity(attempt)
        return {} unless attempt

        { attempt_id: attempt.id, delivery_id: attempt.delivery_id }
      end
    end
  end
end
