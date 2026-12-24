require "jobguard/worker/runtime"

module JobGuard
  module Adapters
    class Direct < Base
      def name
        "direct"
      end

      def capabilities
        verify_installed!
        @capabilities ||= Capabilities.new(adapter: :direct, version: ::ActiveJob::VERSION::STRING, features: { native_jobs: false }) do |entry|
          entry.support(:baseline, :duplicate_replay, note: "runs perform_now in this process; says nothing about a queue")
          others = Scenarios.ids - %i[baseline duplicate_replay]
          entry.reject(*others, note: "needs a real worker")
        end
      end

      def verify_installed!
        require "active_job"
        "active_job #{::ActiveJob::VERSION::STRING}"
      rescue LoadError
        raise PreflightError, "Active Job is not available in this bundle"
      end

      def verify_backend_mode!(_target)
        "in-process replay"
      end

      def verify_target!(target)
        raise UnsupportedError, "direct replay only runs Active Job classes" unless target.kind == :active_job
      end

      def stores
        []
      end

      def queue_store
        "none"
      end

      def real_worker?
        false
      end

      def requires_store?
        false
      end

      def enqueue!(target, session, ordinal:)
        runtime = Worker::Runtime.new(journal: session.journal, plan: session.plan, worker_id: "in-process")
        id = nil
        begin
          target.perform_directly do |job|
            id = job.job_id
            job.singleton_class.prepend(tracking(runtime))
          end
        rescue StandardError
          raise unless id
        end
        DeliveryHandle.new(ordinal: ordinal, id: id, backend_id: nil, kind: target.kind)
      end

      def observe(handle, session)
        last = session.attempts(handle).last
        Observation.of(last&.finished? ? :finished : :failed)
      end

      def cleanup!(_session); end

      private

      def tracking(runtime)
        Module.new do
          define_method(:retry_job) { |*, **| nil }
          define_method(:perform) do |*args, **kwargs, &block|
            runtime.track(delivery_id: job_id, job_class: self.class.name, execution: executions) do
              super(*args, **kwargs, &block)
            end
          end
        end
      end
    end
  end
end
