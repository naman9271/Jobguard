require "json"

module JobGuard
  module JobTarget
    def self.build(job_class, args, kwargs, resolver)
      raise DefinitionError, "job expects a class, got #{job_class.class}" unless job_class.is_a?(Class)

      if active_job?(job_class)
        ActiveJobTarget.new(job_class, args, kwargs, resolver)
      elsif sidekiq_job?(job_class)
        SidekiqTarget.new(job_class, args, kwargs, resolver)
      else
        raise DefinitionError, "#{job_class.name || "anonymous class"} is neither an Active Job class nor a Sidekiq::Job"
      end
    end

    def self.active_job?(job_class)
      !!(defined?(::ActiveJob::Base) && job_class < ::ActiveJob::Base)
    end

    def self.sidekiq_job?(job_class)
      !!(defined?(::Sidekiq::Job) && job_class.include?(::Sidekiq::Job))
    end

    class Base
      attr_reader :job_class

      def initialize(job_class, args, kwargs, resolver)
        raise DefinitionError, "the job class needs a name so the worker process can load it" unless job_class.name
        raise DefinitionError, "pass job arguments either directly or through a block, not both" if resolver && (args.any? || kwargs.any?)

        @job_class = job_class
        @args = args
        @kwargs = kwargs
        @resolver = resolver
        validate_arguments!(args, kwargs) unless resolver
      end

      def class_name
        job_class.name
      end

      def argument_count
        @resolver ? nil : @args.size + @kwargs.size
      end

      def arguments
        @arguments ||= @resolver ? resolve : [@args, @kwargs]
      end

      def perform_directly
        raise UnsupportedError, "direct replay is only available for Active Job classes"
      end

      private

      def resolve
        resolved = @resolver.call
        list = resolved.is_a?(Array) ? resolved : [resolved]
        validate_arguments!(list, {})
        [list, {}]
      end
    end

    class ActiveJobTarget < Base
      def kind
        :active_job
      end

      def resolved_queue(name)
        job_class.queue_name_from_part(name)
      end

      def enqueue(queue)
        args, kwargs = arguments
        job = job_class.new(*args, **kwargs)
        accepted = job.enqueue(queue: queue)
        unless accepted
          reason = job.enqueue_error ? job.enqueue_error.class.to_s : "a callback aborted the enqueue"
          raise EnqueueError, "#{class_name} was not accepted by the queue (#{reason})"
        end

        [job.job_id, job.provider_job_id&.to_s]
      end

      def perform_directly
        args, kwargs = arguments
        job = job_class.new(*args, **kwargs)
        yield job
        job.perform_now
      end

      private

      def validate_arguments!(args, kwargs)
        list = kwargs.empty? ? args : args + [Hash.ruby2_keywords_hash(kwargs)]
        ::ActiveJob::Arguments.serialize(list)
      rescue ::ActiveJob::SerializationError => e
        raise DefinitionError, "#{class_name} arguments cannot be serialized by Active Job: #{Redactor.scrub(e.message)}"
      end
    end

    class SidekiqTarget < Base
      def kind
        :sidekiq_job
      end

      def resolved_queue(name)
        name
      end

      def enqueue(queue)
        args, = arguments
        options = { queue: queue }
        options[:retry_queue] = queue if job_class.get_sidekiq_options["retry_queue"]
        jid = job_class.set(**options).perform_async(*args)
        raise EnqueueError, "#{class_name} was not accepted by Sidekiq (client middleware stopped the push)" unless jid

        [jid, jid]
      end

      private

      def validate_arguments!(args, kwargs)
        raise DefinitionError, "#{class_name} is a native Sidekiq job and cannot take keyword arguments" if kwargs.any?
        return if JSON.parse(JSON.generate(args)) == args

        raise DefinitionError, "#{class_name} arguments must be plain JSON types for native Sidekiq jobs"
      rescue JSON::GeneratorError, JSON::NestingError
        raise DefinitionError, "#{class_name} arguments cannot be converted to JSON"
      end
    end
  end
end
