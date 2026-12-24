require "jobguard/adapters/base"

module JobGuard
  module Adapters
    @registry = {}
    @libraries = {}

    class << self
      def register(name, library: nil, &factory)
        raise ArgumentError, "an adapter needs a block that returns its class" unless factory

        @registry[name.to_sym] = factory
        @libraries[name.to_sym] = library
      end

      def library(name)
        @libraries[name.to_sym]
      end

      def names
        @registry.keys
      end

      def fetch(name)
        factory = @registry[name.to_s.to_sym]
        raise ConfigurationError, "unknown adapter #{name.inspect}; known adapters: #{names.join(", ")}" unless factory

        factory.call.new
      end

      def capabilities(name)
        fetch(name).capabilities
      end
    end

    register(:sidekiq) do
      require "jobguard/adapters/sidekiq"
      Sidekiq
    end

    register(:solid_queue) do
      require "jobguard/adapters/solid_queue"
      SolidQueue
    end

    register(:good_job) do
      require "jobguard/adapters/good_job"
      GoodJob
    end

    register(:direct) do
      require "jobguard/adapters/direct"
      Direct
    end
  end
end
