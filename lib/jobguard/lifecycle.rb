module JobGuard
  class Lifecycle
    TERMINAL = Status::ALL

    TRANSITIONS = {
      created: %i[validated cleaning],
      validated: %i[ready cleaning],
      ready: %i[running cleaning],
      running: %i[evaluating cleaning],
      evaluating: %i[cleaning],
      cleaning: TERMINAL
    }.freeze

    attr_reader :state, :history

    def initialize
      @state = :created
      @history = [:created]
    end

    def advance(target)
      allowed = TRANSITIONS.fetch(state, [])
      raise LifecycleError, "cannot move from #{state} to #{target}" unless allowed.include?(target)

      @history << target
      @state = target
    end

    def finish(status, cleanup_succeeded:)
      unless cleanup_succeeded || status == Status::INFRASTRUCTURE_ERROR
        raise LifecycleError, "a run with failed cleanup can only finish as infrastructure_error"
      end

      advance(status)
    end

    def terminal?
      TERMINAL.include?(state)
    end
  end
end
