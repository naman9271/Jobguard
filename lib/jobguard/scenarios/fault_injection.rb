module JobGuard
  module Scenarios
    class FaultInjection < Base
      include InjectedFaults
      include Overlap

      describe :fault_injection, "S13", "Several controlled faults at named checkpoints, with one or two deliveries"

      class << self
        def fault_types
          %i[raise_once raise_times raise_always delay]
        end

        def several_faults?
          true
        end

        def repeatable?
          true
        end

        def takes_dependency?
          true
        end
      end

      def concurrent?
        spec.deliveries.fetch("concurrent")
      end

      def worker_count
        concurrent? ? PARTIES : 1
      end

      def validate!
        raise DefinitionError, "concurrent delivery needs exactly #{PARTIES} deliveries" if concurrent? && spec.deliveries.fetch("count") != PARTIES
        return if spec.faults.any? || spec.dependency || spec.deliveries.fetch("count") > 1

        raise DefinitionError, "#{id} needs a fault, a dependency plan or more than one delivery"
      end

      def faults(session)
        list = planned_faults(session)
        concurrent? ? list + [barrier(session, id: "barrier")] : list
      end

      def execute(session)
        handles = deliver(session)
        require_faults(session)
        require_overlap(session) if concurrent?
        require_dependency(session) if spec.dependency
        handles.each do |handle|
          require_retry_policy(session, handle)
          verify_delivery(session, handle)
        end
        require_worker_process(session)
      end

      private

      def deliver(session)
        count = spec.deliveries.fetch("count")
        return Array.new(count) { deliver_and_settle(session) } unless concurrent?

        Array.new(count) { session.deliver }.each { |handle| session.settle(handle) }
      end
    end
  end
end
