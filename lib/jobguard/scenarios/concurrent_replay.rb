module JobGuard
  module Scenarios
    class ConcurrentReplay < Base
      include Overlap

      describe :concurrent_replay, "S04", "Two workers run the same logical job at the same time"

      def self.fault_types
        %i[barrier]
      end

      def worker_count
        PARTIES
      end

      def faults(session)
        [barrier(session, spec.fault)]
      end

      def execute(session)
        handles = Array.new(PARTIES) { session.deliver }
        handles.each { |handle| session.settle(handle) }
        require_overlap(session)
        handles.each { |handle| verify_delivery(session, handle) }
        require_worker_process(session)
      end
    end
  end
end
