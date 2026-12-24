module JobGuard
  module Infrastructure
    module Uninterrupted
      SIGNALS = %w[INT TERM].freeze
      NOTICE = "jobguard: stopping the worker and clearing the queue first\n".freeze

      @lock = Mutex.new
      @depth = 0

      class << self
        def call
          enter
          yield
        ensure
          leave
        end

        private

        def enter
          @lock.synchronize do
            @depth += 1
            @previous = SIGNALS.to_h { |name| [name, Signal.trap(name) { $stderr.syswrite(NOTICE) }] } if @depth == 1
          end
        end

        def leave
          @lock.synchronize do
            @depth -= 1
            @previous.each { |name, handler| Signal.trap(name, handler || "DEFAULT") } if @depth.zero?
          end
        end
      end
    end
  end
end
