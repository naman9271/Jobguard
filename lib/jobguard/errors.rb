require "timeout"

module JobGuard
  FATAL = [SignalException, NoMemoryError, (Timeout::ExitException if defined?(Timeout::ExitException))].compact.freeze

  class Error < StandardError
    def category
      "infrastructure"
    end
  end

  class ConfigurationError < Error
    def category
      "configuration"
    end
  end

  class DefinitionError < Error
    def category
      "definition"
    end
  end

  class PreflightError < Error
    def category
      "preflight"
    end
  end

  class UnsafeEnvironmentError < PreflightError; end
  class UnsafeEndpointError < PreflightError; end
  class OwnershipError < PreflightError; end

  class LifecycleError < Error; end
  class WorkerBootError < Error; end
  class ProcessOwnershipError < Error; end
  class EnqueueError < Error; end
  class JournalLimitError < Error; end

  class ProbeError < Error
    def category
      "probe"
    end
  end

  class CleanupError < Error
    def category
      "cleanup"
    end
  end

  class ReportError < Error
    def category
      "report"
    end
  end

  class UnsupportedError < Error
    def category
      "unsupported"
    end
  end

  class InconclusiveError < Error
    def category
      "inconclusive"
    end
  end

  class DeadlineExceeded < InconclusiveError; end

  class InjectedFault < StandardError; end
end
