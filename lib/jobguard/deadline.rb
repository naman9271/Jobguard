module JobGuard
  class Deadline
    MONOTONIC = -> { Process.clock_gettime(Process::CLOCK_MONOTONIC) }

    attr_reader :label, :seconds

    def self.after(seconds, label: "operation", clock: MONOTONIC)
      new(seconds, label: label, clock: clock)
    end

    def initialize(seconds, label: "operation", clock: MONOTONIC)
      @seconds = Float(seconds)
      raise ArgumentError, "deadline must be positive" unless @seconds.positive? && @seconds.finite?

      @label = label
      @clock = clock
      @expires_at = clock.call + @seconds
    end

    def remaining
      [@expires_at - @clock.call, 0.0].max
    end

    def expired?
      remaining.zero?
    end

    def check!
      raise DeadlineExceeded, "#{label} exceeded its #{format_seconds} deadline" if expired?
    end

    def wait_until(interval:)
      loop do
        value = yield
        return value if value
        return nil if expired?

        sleep([interval, remaining].min)
      end
    end

    def wait_until!(interval:, &block)
      wait_until(interval: interval, &block) || raise(DeadlineExceeded, "#{label} exceeded its #{format_seconds} deadline")
    end

    private

    def format_seconds
      "#{seconds.to_i == seconds ? seconds.to_i : seconds}s"
    end
  end
end
