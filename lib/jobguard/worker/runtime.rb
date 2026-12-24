require "securerandom"

module JobGuard
  module Worker
    Attempt = Data.define(:id, :delivery_id, :job_class, :execution)

    class Runtime
      ATTEMPT_KEY = :jobguard_attempt
      LATEST_KEY = :jobguard_latest_attempt
      JOB_THREAD_KEY = :jobguard_job_thread
      FAILED_KEY = :jobguard_failed_attempt
      INTERRUPTIONS = %w[
        Sidekiq::Shutdown Sidekiq::JobRetry::Skip Sidekiq::Job::Interrupted ActiveJob::Continuation::Interrupt GoodJob::InterruptError
      ].freeze

      attr_reader :journal, :plan, :worker_id

      def initialize(journal:, plan:, worker_id: nil)
        @journal = journal
        @plan = plan
        @worker_id = worker_id
        @checkpoints = Faults::Checkpoint.new(plan: plan, journal: journal)
        @attempted = {}
        @running = {}
        @lock = Mutex.new
      end

      def attempted?(delivery_id)
        @attempted.key?(delivery_id)
      end

      def running?
        !current_attempt.nil?
      end

      def current_attempt
        Thread.current.thread_variable_get(ATTEMPT_KEY) || inherited_attempt
      end

      def latest_attempt
        current_attempt || Thread.current.thread_variable_get(LATEST_KEY) || only_attempt
      end

      def forget_latest_attempt
        Thread.current.thread_variable_set(LATEST_KEY, nil)
      end

      def performed(delivery_id, error)
        attempt = Thread.current.thread_variable_get(FAILED_KEY)
        Thread.current.thread_variable_set(FAILED_KEY, nil)
        forget_latest_attempt
        return if error || attempt&.delivery_id != delivery_id

        journal.append("error_handled", attempt_id: attempt.id, delivery_id: delivery_id)
      end

      def ready!(**data)
        journal.append("worker_ready", worker_id: worker_id, **data)
      end

      def track(delivery_id:, job_class:, execution:, backend_id: nil)
        attempt = Attempt.new(id: SecureRandom.hex(6), delivery_id: delivery_id, job_class: job_class, execution: execution)
        previous = Thread.current.thread_variable_get(ATTEMPT_KEY)
        outer = current_attempt
        enter(attempt, nested: !outer.nil?)
        ending = nil
        error_class = nil
        journal.append("attempt_started", **describe(attempt), backend_id: backend_id, within: outer&.id)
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
          Thread.current.thread_variable_set(FAILED_KEY, ending == "attempt_failed" ? attempt : nil)
          journal.append(ending || "attempt_interrupted", **describe(attempt), error_class: error_class)
          leave(attempt, previous)
        end
      end

      def checkpoint(name)
        @checkpoints.reach(name, current_attempt)
      end

      private

      def enter(attempt, nested:)
        Thread.current.thread_variable_set(ATTEMPT_KEY, attempt)
        Thread.current.thread_variable_set(LATEST_KEY, attempt)
        Thread.current.thread_variable_set(JOB_THREAD_KEY, true)
        Fiber[ATTEMPT_KEY] = attempt
        @lock.synchronize do
          @attempted[attempt.delivery_id] = true unless nested
          @running[attempt.id] = attempt
        end
      end

      def leave(attempt, previous)
        @lock.synchronize { @running.delete(attempt.id) }
        Fiber[ATTEMPT_KEY] = previous
        Thread.current.thread_variable_set(ATTEMPT_KEY, previous)
      end

      def inherited_attempt
        attempt = Fiber[ATTEMPT_KEY]
        attempt if attempt && @lock.synchronize { @running.key?(attempt.id) }
      end

      def only_attempt
        return if Thread.current.thread_variable_get(JOB_THREAD_KEY)

        @lock.synchronize { @running.values.first if @running.size == 1 }
      end

      def describe(attempt)
        { attempt_id: attempt.id, delivery_id: attempt.delivery_id, job_class: attempt.job_class, execution: attempt.execution }
      end

      def interruption?(error)
        error.is_a?(SignalException) || error.is_a?(SystemExit) || INTERRUPTIONS.include?(error.class.name)
      end
    end
  end
end
