module JobGuard
  module Scenarios
    class DuplicateReplay < Base
      describe :duplicate_replay, "S02", "The same logical job delivered twice, one after the other"

      def execute(session)
        handles = Array.new(2) { deliver_and_settle(session) }
        distinct = handles.map(&:id).uniq.size == 2
        session.evidence.require("two distinct deliveries", distinct, handles.map { |handle| "##{handle.ordinal}" }.join(", "))
        handles.each { |handle| verify_delivery(session, handle) }
        require_worker_process(session)
      end

      def limitations
        ["Sequential replay enqueues the job twice; it is not the backend redelivering a crashed job."]
      end
    end
  end
end
