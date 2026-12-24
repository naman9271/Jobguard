module JobGuard
  class Repetition
    AFTER = "after_perform".freeze

    def initialize(session, after: [], path: nil, elsewhere: false)
      @session = session
      @after = after + [AFTER]
      @path = path
      @elsewhere = elsewhere
      @events = session.journal ? session.journal.events : []
    end

    def shown?(times)
      performed.size > 1 || (!@elsewhere && repeated_after_acceptance?(times))
    end

    def detail
      text = "#{@session.attempts.size} attempt(s), #{performed.size} of them known to have reached the effect"
      return text if performed.size > 1
      return "#{text}; name the request that is the effect with check.path" if ambiguous?

      "#{text}; aim the fault at after_perform, or at a checkpoint right after the effect and name it with check.after"
    end

    private

    def ambiguous?
      requests.any? && (@elsewhere || requests.map { |event| operation(event) }.uniq.size > 1)
    end

    def performed
      @performed ||= @session.attempts.select { |attempt| attempt.finished? || stopped_late.key?(attempt.id) }
    end

    def stopped_late
      @stopped_late ||= begin
        faults = @events.select { |event| event.type == "fault_triggered" && event["fault"] != "delay" }
        faults.select { |event| @after.include?(event["checkpoint"]) }.to_h { |event| [event["attempt_id"], true] }
      end
    end

    def requests
      @requests ||= @events.select do |event|
        event.type == "dependency_request" && Infrastructure::HttpFixture.effect?(event["method"]) && (@path.nil? || event["path"] == @path)
      end
    end

    def operation(event)
      [event["method"], event["path"]]
    end

    def repeated_after_acceptance?(times)
      accepted = requests.select { |event| event["accepted"] }.uniq { |event| operation(event) }
      accepted.any? && accepted.all? { |event| attempted_later?(event) || requested_again?(event, times) }
    end

    def attempted_later?(accepted)
      @session.attempts.any? { |attempt| attempt.started_index > accepted.index }
    end

    def requested_again?(accepted, times)
      requests.count { |event| event.index >= accepted.index && operation(event) == operation(accepted) } > times
    end
  end
end
