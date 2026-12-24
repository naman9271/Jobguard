module JobGuard
  class Settlement
    OUTCOMES = %i[completed failed discarded lost missing unresolved not_enqueued].freeze

    def initialize(session, clock: Deadline::MONOTONIC)
      @session = session
      @clock = clock
      @seen = {}
    end

    def outcome(handle)
      observation = @session.observe(handle)
      log = @session.attempt_log
      last = log.attempts(handle.id).last
      return retry_seen(handle, observation) if observation.state == :retrying
      return waiting(handle) if retry_after?(log, handle, last)
      return discarded?(log, handle, last) ? :discarded : :failed if observation.state == :failed
      return waiting(handle) unless %i[finished absent].include?(observation.state)

      gone(log, handle, last, observation)
    end

    private

    def gone(log, handle, last, observation)
      return never_ran(log, handle, observation) unless last
      return :completed if last.finished?
      return waiting(handle) if last.running?

      if last.abandoned? || last.interrupted?
        return observation.state == :finished ? :completed : settle(handle, :lost, window: @session.config.recovery_window_seconds)
      end

      settle(handle, ending(log, handle, last), window: @session.config.settle_seconds)
    end

    def never_ran(log, handle, observation)
      return settle(handle, :discarded, window: @session.config.settle_seconds) if discarded?(log, handle, nil)

      settle(handle, observation.state == :finished ? :discarded : :missing, window: @session.config.recovery_window_seconds)
    end

    def ending(log, handle, last)
      return :discarded if discarded?(log, handle, last)

      stopped = log.for_delivery("retry_stopped", handle.id).any? { |event| event.index > last.started_index }
      handled = log.for_delivery("error_handled", handle.id).any? { |event| event["attempt_id"] == last.id }
      handled && !stopped ? :completed : :failed
    end

    def retry_after?(log, handle, last)
      return false unless last

      log.for_delivery("retry_observed", handle.id).any? do |event|
        event["failed_attempt_id"] ? event["failed_attempt_id"] == last.id : event.index > last.started_index
      end
    end

    def retry_seen(handle, observation)
      @session.note_backend_retry(handle, observation.detail) if observation.detail && observation.detail != "active_job"
      waiting(handle)
    end

    def discarded?(log, handle, last)
      log.for_delivery("job_discarded", handle.id).any? { |event| last.nil? || event.index > last.started_index }
    end

    def waiting(handle)
      @seen.delete(handle.id)
      nil
    end

    def settle(handle, outcome, window:)
      current, since = @seen[handle.id]
      if current != outcome
        @seen[handle.id] = [outcome, @clock.call]
        return nil
      end

      outcome if @clock.call - since >= window
    end
  end
end
