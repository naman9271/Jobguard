module JobGuard
  module Scenarios
    module Overlap
      PARTIES = 2

      private

      def barrier(session, definition = nil, id: "fault-1")
        definition ||= ScenarioBuilder::FaultDefinition.new(type: :barrier, checkpoint: "before_perform")
        build_fault(session, definition, id: id, limit: nil, parties: PARTIES, hold_seconds: [spec.timeout / 3.0, 10].min)
      end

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
