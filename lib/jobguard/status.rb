module JobGuard
  module Status
    PASSED = :passed
    FAILED = :failed
    INCONCLUSIVE = :inconclusive
    UNSUPPORTED = :unsupported
    INFRASTRUCTURE_ERROR = :infrastructure_error

    ALL = [PASSED, FAILED, INCONCLUSIVE, UNSUPPORTED, INFRASTRUCTURE_ERROR].freeze

    EXIT_CODES = {
      PASSED => 0,
      FAILED => 1,
      INCONCLUSIVE => 3,
      UNSUPPORTED => 2,
      INFRASTRUCTURE_ERROR => 2
    }.freeze

    EXIT_PRECEDENCE = [2, 3, 1, 0].freeze

    def self.exit_code(status, optional: false)
      return 0 if optional && status == UNSUPPORTED

      EXIT_CODES.fetch(status)
    end

    def self.combine(codes)
      EXIT_PRECEDENCE.find { |code| codes.include?(code) } || 2
    end

    def self.exit_code_for(results)
      combine(results.map(&:exit_code))
    end
  end
end
