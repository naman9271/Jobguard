require "time"

module JobGuard
  class Timeline
    LIMIT = 200
    FIELDS = %w[
      ordinal checkpoint fault fault_id mechanism error_class exit_status signal worker_id job_class queue requested_queue wait
      name status action accepted duplicate key_digest passed type
    ].freeze
    CLOCK_TOLERANCE_MS = 50
    ENDINGS = AttemptLog::ENDINGS.keys.freeze
    WORKER_STOPS = %w[worker_signaled worker_killed].freeze

    def initialize(events:, deliveries:, children:, started_at:, damaged: 0)
      @events = events
      @started_at = started_at
      @damaged = damaged
      @jobs = (deliveries + children).to_h { |handle| [handle.id, handle.ordinal] }
      @attempts = {}
      @processes = {}
    end

    def entries
      @entries ||= begin
        link
        @events.map { |event| entry(event) }.then { |list| shorten(list) }
      end
    end

    def notes
      notes = []
      notes << "The timeline shows #{entries.size} of #{@events.size} events. #{left_out}" if @events.size > LIMIT
      notes << "#{@damaged} journal line(s) could not be read." if @damaged.positive?
      notes.concat(open_attempts, repeated_events, clock_steps)
    end

    private

    def entry(event)
      @attempts[event["attempt_id"]] ||= @attempts.size + 1 if event["attempt_id"]
      @processes[event.pid] ||= @processes.size + 1
      cause, link = @causes[event.index]
      {
        "seq" => event.index, "event" => event.type, "at_ms" => milliseconds(event), "source" => event.source, "process" => @processes[event.pid],
        "delivery" => @jobs[event["delivery_id"]], "attempt" => @attempts[event["attempt_id"]], "parent" => @jobs[event["parent_delivery_id"]],
        "cause" => cause, "link" => link
      }.merge(event.data.slice(*FIELDS)).compact
    end

    def milliseconds(event)
      ((Time.iso8601(event.at) - @started_at) * 1000).round
    end

    def link
      @causes = {}
      @starts = {}
      @open = {}
      @failures = {}
      @faults = {}
      @retries = {}
      @stop = nil
      origins = @events.select { |event| %w[enqueued child_enqueued].include?(event.type) }
      @origins = origins.reverse.to_h { |event| [event["delivery_id"], event.index] }
      @events.each { |event| link_event(event) }
    end

    def link_event(event)
      cause, link = cause_of(event)
      @causes[event.index] = [cause, link || "observed"] if cause
      remember(event)
    end

    def cause_of(event)
      case event.type
      when "attempt_started" then @retries.delete(event["delivery_id"]) || (@origins[event["delivery_id"]] unless @failures.key?(event["delivery_id"]))
      when "child_enqueued" then @starts[event["parent_attempt_id"]]
      when "retry_observed", "retry_stopped", "job_discarded", "error_handled", "retry_routed", "manual_recovery" then @failures[event["delivery_id"]]
      when "dependency_request" then @open.size == 1 ? [@open.values.first, "inferred"] : nil
      when "worker_stopped" then @stop
      when *ENDINGS then ending_cause(event)
      else @starts[event["attempt_id"]]
      end
    end

    def ending_cause(event)
      return @stop if event.type == "attempt_interrupted" && @stop

      (@faults[event["attempt_id"]] if event.type == "attempt_failed") || @starts[event["attempt_id"]]
    end

    def remember(event)
      case event.type
      when "attempt_started" then @open[event["attempt_id"]] = @starts[event["attempt_id"]] = event.index
      when "fault_triggered" then @faults[event["attempt_id"]] = event.index unless event["fault"] == "delay"
      when "retry_observed", "manual_recovery" then @retries[event["delivery_id"]] = event.index
      when *WORKER_STOPS then @stop = event.index
      when *ENDINGS
        @open.delete(event["attempt_id"])
        @failures[event["delivery_id"]] = event.index unless event.type == "attempt_finished"
      end
    end

    def shorten(list)
      return list if list.size <= LIMIT

      referenced = list.to_h { |item| [item["cause"], true] }
      surplus = list.size - LIMIT
      quiet = list.select { |item| item["event"] == "checkpoint_reached" && !referenced.key?(item["seq"]) }
      dropped = quiet.drop(1).first(surplus).to_h { |item| [item["seq"], true] }
      kept = list.reject { |item| dropped.key?(item["seq"]) }
      kept.size <= LIMIT ? kept : kept.first(LIMIT / 2) + kept.last(LIMIT / 2)
    end

    def left_out
      kept = entries.to_h { |item| [item["seq"], true] }
      types = @events.reject { |event| kept.key?(event.index) }.map(&:type).tally
      "Left out: #{types.map { |type, count| "#{count} #{type}" }.join(", ")}."
    end

    def open_attempts
      return [] if @open.empty?

      ["#{@open.size} attempt(s) have no recorded end."]
    end

    def repeated_events
      starts = @events.select { |event| event.type == "attempt_started" }.map { |event| event["attempt_id"] }
      extra = starts.size - starts.uniq.size
      extra.positive? ? ["#{extra} attempt start(s) were recorded twice."] : []
    end

    def clock_steps
      steps = @events.each_cons(2).count { |before, after| milliseconds(before) - milliseconds(after) > CLOCK_TOLERANCE_MS }
      steps.zero? ? [] : ["The clock went backwards #{steps} time(s). Events are in the order in which they were recorded."]
    end
  end
end
