module JobGuard
  module Scenarios
    class Baseline < Base
      describe :baseline, "S01", "One delivery through the real queue and worker"

      def execute(session)
        handle = deliver_and_settle(session)
        verify_delivery(session, handle)
        require_worker_process(session)
      end
    end
  end
end
