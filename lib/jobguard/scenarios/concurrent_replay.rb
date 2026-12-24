module JobGuard
  module Scenarios
    class ConcurrentReplay < Base
      PARTIES = 2

      describe :concurrent_replay, "S04", "Two workers run the same logical job at the same time"

      def self.fault_types
        %i[barrier]
      end

      def worker_count
        PARTIES
      end

      def faults(session)
        definition = spec.fault || ScenarioBuilder::FaultDefinition.new(type: :barrier, checkpoint: "before_perform", error_class: nil, attempt: nil)
        [build_fault(session, definition, limit: nil, parties: PARTIES, hold_seconds: [spec.timeout / 3.0, 10].min)]
      end

      def execute(session)
        handles = Array.new(PARTIES) { session.deliver }
        handles.each { |handle| session.settle(handle) }
        require_overlap(session)
        handles.each { |handle| verify_delivery(session, handle) }
        require_worker_process(session)
      end

      private

      def require_overlap(session)
        arrivals = session.journal.events("barrier_arrived")
        released = session.journal.events("barrier_released")
        by_id = session.attempts.to_h { |attempt| [attempt.id, attempt] }
        attempts = arrivals.filter_map { |event| by_id[event["attempt_id"]] }
        overlapped = released.size == PARTIES && attempts.map(&:delivery_id).uniq.size == PARTIES &&
                     attempts.all? { |attempt| attempt.ended_index.nil? || attempt.ended_index > arrivals.last.index }
        session.evidence.record("overlapping_attempts", overlapped ? PARTIES : attempts.size)
        session.evidence.record("overlapping_processes", attempts.map(&:pid).uniq.size)
        detail = overlapped ? "both attempts met at the barrier" : "the attempts never met; a lock, a concurrency limit or an early exit kept them apart"
        session.evidence.require("the attempts overlapped", overlapped, detail)
      end
    end
  end
end
