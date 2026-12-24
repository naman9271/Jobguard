require "json"
require "jobguard/version"
require "jobguard/errors"
require "jobguard/status"
require "jobguard/deadline"
require "jobguard/redactor"
require "jobguard/lifecycle"
require "jobguard/configuration"
require "jobguard/capabilities"
require "jobguard/infrastructure/atomic_file"
require "jobguard/infrastructure/process_table"
require "jobguard/infrastructure/query_cache"
require "jobguard/infrastructure/event_journal"
require "jobguard/infrastructure/resource_manifest"
require "jobguard/infrastructure/worker_supervisor"
require "jobguard/infrastructure/endpoint"
require "jobguard/infrastructure/ownership"
require "jobguard/infrastructure/databases"
require "jobguard/infrastructure/postgres_database"
require "jobguard/infrastructure/sqlite_database"
require "jobguard/infrastructure/redis_store"
require "jobguard/infrastructure/http_fixture"
require "jobguard/infrastructure/preflight"
require "jobguard/faults/plan"
require "jobguard/faults/checkpoint"
require "jobguard/assertions/probe"
require "jobguard/scenarios"
require "jobguard/job_target"
require "jobguard/adapters"
require "jobguard/attempt_log"
require "jobguard/evidence"
require "jobguard/observations"
require "jobguard/settlement"
require "jobguard/session"
require "jobguard/scenario_builder"
require "jobguard/result"
require "jobguard/reporters"
require "jobguard/runner"

module JobGuard
  Definition = Data.define(:name, :block) do
    def run
      built = block.call
      case built
      when ScenarioBuilder then built.named(name).run
      when Result then built
      else raise DefinitionError, "scenario #{name.inspect} must return JobGuard.scenario(...), got #{built.class}"
      end
    end
  end

  class << self
    attr_accessor :worker_runtime, :adapter_override

    def configure(&)
      @configuration = Configuration.build(&).tap { |config| Redactor.patterns = config.redact }
    end

    def configuration
      @configuration ||= Configuration.build
    end

    def enable_diagnostics
      @configuration = configuration.with(diagnostics: true)
    end

    def scenario(id, adapter: nil, name: nil)
      ScenarioBuilder.new(id, adapter: adapter, name: name)
    end

    def define(name, &block)
      raise DefinitionError, "define needs a name and a block" if name.to_s.strip.empty? || block.nil?
      raise DefinitionError, "a scenario named #{name.inspect} is already defined" if definitions.any? { |item| item.name == name.to_s }

      definitions << Definition.new(name: name.to_s, block: block)
      nil
    end

    def definitions
      @definitions ||= []
    end

    def checkpoint(name)
      worker_runtime&.checkpoint(name)
      nil
    end

    def reset!
      @configuration = nil
      @definitions = []
      @adapter_override = nil
      @worker_runtime = nil
      Redactor.patterns = []
    end
  end
end
