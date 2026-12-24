module JobGuard
  module Scenarios
    module InjectedFaults
      private

      def planned_faults(session, first: 1)
        spec.faults.each_with_index.map do |definition, index|
          build_fault(session, definition, id: "fault-#{first + index}", limit: limit_of(definition), hold_seconds: nil)
        end
      end

      def limit_of(definition)
        { raise_times: definition.times, raise_always: nil }.fetch(definition.type, 1)
      end

      def require_faults(session)
        fired = session.journal.events("fault_triggered")
        require_known_error(fired)
        session.plan.faults.reject { |fault| fault.type == "barrier" }.each { |fault| require_fault_fired(session, fault, fired) }
        session.evidence.record("faults_fired", fired.size)
        require_failures(session, fired.reject { |event| event["fault"] == "delay" })
      end

      def require_failures(session, raised)
        return if raised.empty?

        states = session.attempt_log.attempts.to_h { |attempt| [attempt.id, attempt] }
        swallowed = raised.reject { |event| states[event["attempt_id"]]&.failed? }
        points = swallowed.map { |event| event["checkpoint"] }.uniq.join(", ")
        detail = "the job swallowed the error at #{points}" if swallowed.any?
        session.evidence.require("every injected error failed its attempt", swallowed.empty?, detail)
      end

      def require_fault_fired(session, fault, fired)
        count = fired.count { |event| event["fault_id"] == fault.id }
        wanted = fault.limit || 1
        detail = count.zero? ? "the worker never reached this checkpoint" : "#{count} of #{fault.limit || "every time"}"
        session.evidence.require("#{fault.type} fired at #{fault.checkpoint}", count >= wanted, detail)
      end

      def require_retry_policy(session, handle)
        attempts = session.attempts(handle)
        return unless attempts.size == 1 && attempts.first.failed? && spec.expected_outcome == :completed
        return unless %i[failed discarded].include?(session.outcomes[handle.id]) && fault_in?(session, attempts.first)

        raise UnsupportedError,
              "#{spec.target.class_name} has no automatic retry for #{attempts.first.error_class}: the job ended as #{session.outcomes[handle.id]} " \
              "right after it"
      end

      def fault_in?(session, attempt)
        session.journal.events("fault_triggered").any? { |event| event["attempt_id"] == attempt.id && event["fault"] != "delay" }
      end
    end
  end
end
