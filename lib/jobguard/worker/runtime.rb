require "securerandom"

module JobGuard
  module Worker
    Attempt = Data.define(:id, :delivery_id, :job_class, :execution)

    class Runtime
      ATTEMPT_KEY = :jobguard_attempt
      INTERRUPTIONS = %w[Sidekiq::Shutdown ActiveJob::Continuation::Interrupt GoodJob::InterruptError].freeze

      attr_reader :journal, :plan, :worker_id

      def initialize(journal:, plan:, worker_id: nil)
        @journal = journal
        @plan = plan
        @worker_id = worker_id
        @checkpoints = Faults::Checkpoint.new(plan: plan, journal: journal)
      end

      def ready!(**data)
        journal.append("worker_ready", worker_id: worker_id, **data)
      end

      def track(delivery_id:, job_class:, execution:, backend_id: nil)
        attempt = Attempt.new(id: SecureRandom.hex(6), delivery_id: delivery_id, job_class: job_class, execution: execution)
        previous = Thread.current.thread_variable_get(ATTEMPT_KEY)
        Thread.current.thread_variable_set(ATTEMPT_KEY, attempt)
        ending = nil
        error_class = nil
        journal.append("attempt_started", **describe(attempt), backend_id: backend_id)
        begin
          checkpoint("before_perform")
          value = yield
          checkpoint("after_perform")
          ending = "attempt_finished"
          value
        rescue Exception => e
          ending = interruption?(e) ? "attempt_interrupted" : "attempt_failed"
          error_class = e.class.name
          raise
        ensure
          journal.append(ending || "attempt_interrupted", **describe(attempt), error_class: error_class)
          Thread.current.thread_variable_set(ATTEMPT_KEY, previous)
        end
      end

      def checkpoint(name)
        @checkpoints.reach(name, Thread.current.thread_variable_get(ATTEMPT_KEY))
      end

      private

      def describe(attempt)
        { attempt_id: attempt.id, delivery_id: attempt.delivery_id, job_class: attempt.job_class, execution: attempt.execution }
      end

      def interruption?(error)
        error.is_a?(SignalException) || error.is_a?(SystemExit) || INTERRUPTIONS.include?(error.class.name)
      end
    end
  end
end
