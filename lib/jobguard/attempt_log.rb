module JobGuard
  class AttemptLog
    Attempt = Struct.new(:id, :delivery_id, :job_class, :pid, :execution, :state, :error_class, :started_index, :ended_index, keyword_init: true) do
      def finished?
        state == :finished
      end

      def failed?
        state == :failed
      end

      def interrupted?
        state == :interrupted
      end

      def abandoned?
        state == :abandoned
      end

      def running?
        state == :running
      end
    end

    ENDINGS = { "attempt_finished" => :finished, "attempt_failed" => :failed, "attempt_interrupted" => :interrupted }.freeze

    attr_reader :events

    def initialize(events)
      @events = events
      @attempts = {}
      events.each { |event| apply(event) }
    end

    def attempts(delivery_id = nil)
      delivery_id ? @attempts.values.select { |attempt| attempt.delivery_id == delivery_id } : @attempts.values
    end

    def for_delivery(type, delivery_id)
      events.select { |event| event.type == type && event["delivery_id"] == delivery_id }
    end

    private

    def apply(event)
      if event.type == "attempt_started"
        @attempts[event["attempt_id"]] = Attempt.new(
          id: event["attempt_id"], delivery_id: event["delivery_id"], job_class: event["job_class"], pid: event.pid,
          execution: event["execution"], state: :running, started_index: event.index
        )
      elsif ENDINGS.key?(event.type)
        close(event)
      elsif event["gone_pid"]
        @attempts.each_value { |attempt| attempt.state = :abandoned if attempt.running? && attempt.pid == event["gone_pid"] }
      end
    end

    def close(event)
      attempt = @attempts[event["attempt_id"]]
      return unless attempt&.running?

      attempt.state = ENDINGS.fetch(event.type)
      attempt.error_class = event["error_class"]
      attempt.ended_index = event.index
    end
  end
end
