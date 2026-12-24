module JobGuard
  class Observations
    attr_reader :run_id, :job_outcome, :dependency

    def initialize(run_id:, attempts:, deliveries:, job_outcome:, dependency: nil)
      @run_id = run_id
      @attempts = attempts
      @deliveries = deliveries
      @job_outcome = job_outcome
      @dependency = dependency
      freeze
    end

    def attempt_count
      @attempts.size
    end

    def failed_attempt_count
      @attempts.count(&:failed?)
    end

    def delivery_count
      @deliveries.size
    end

    def accepted_requests
      dependency&.accepted_requests
    end

    def accepted_effects
      dependency&.accepted_effects
    end

    def request_count
      dependency&.requests&.size
    end
  end
end
