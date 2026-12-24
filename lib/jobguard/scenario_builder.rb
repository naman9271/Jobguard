module JobGuard
  class ScenarioBuilder
    FaultDefinition = Data.define(:type, :checkpoint, :error_class, :attempt, :drain) do
      def initialize(type:, checkpoint:, error_class: nil, attempt: nil, drain: false)
        super
      end
    end

    Spec = Struct.new(
      :name, :adapter_name, :target, :fault, :probes, :expected_outcome, :expected_attempts, :recovery,
      :transaction, :dependency, :timeout, :optional, :scenario, keyword_init: true
    )

    EXPECTED_OUTCOMES = %i[completed failed discarded lost not_enqueued any].freeze
    RECOVERIES = %i[automatic manual].freeze

    attr_reader :scenario_class, :label

    def initialize(scenario, adapter: nil, name: nil, config: nil)
      @scenario_class = Scenarios.fetch(scenario)
      @adapter = adapter
      @label = name
      @config = config
      @probes = []
      @optional = false
    end

    def job(job_class, *args, **kwargs, &resolver)
      raise DefinitionError, "a scenario tests one job; it already has #{@target.class_name}" if @target

      @target = JobTarget.build(job_class, args, kwargs, resolver)
      self
    end

    def fault(type, checkpoint:, error: nil, attempt: nil, drain: false)
      allowed = scenario_class.fault_types
      raise DefinitionError, "#{scenario_class.id} does not take a fault" if allowed.empty?
      raise DefinitionError, "#{scenario_class.id} accepts #{allowed.map(&:inspect).join(", ")}, got #{type.inspect}" unless allowed.include?(type)
      raise DefinitionError, "attempt must be a positive Integer" unless attempt.nil? || (attempt.is_a?(Integer) && attempt.positive?)
      raise DefinitionError, "drain only applies to :terminate_worker" if drain && type != :terminate_worker

      @fault = FaultDefinition.new(
        type: type, checkpoint: Faults::Plan.checkpoint_name!(checkpoint), error_class: error_name(error), attempt: attempt, drain: drain
      )
      self
    end

    def expect(name, **comparison, &)
      @probes << Assertions::Probe.new(name, comparison, block_given? ? proc(&) : nil)
      self
    end

    def expect_outcome(outcome)
      raise DefinitionError, "expected outcome must be one of #{EXPECTED_OUTCOMES.join(", ")}" unless EXPECTED_OUTCOMES.include?(outcome)

      @expected_outcome = outcome
      self
    end

    def expect_attempts(count)
      raise DefinitionError, "expected attempts must be a positive Integer" unless count.is_a?(Integer) && count.positive?

      @expected_attempts = count
      self
    end

    def recovery(policy)
      raise DefinitionError, "recovery must be one of #{RECOVERIES.join(", ")}" unless RECOVERIES.include?(policy)
      raise DefinitionError, "#{scenario_class.id} has no recovery step" unless scenario_class <= Scenarios::Interruption

      @recovery = policy
      self
    end

    def transaction(on: nil, &body)
      raise DefinitionError, "#{scenario_class.id} does not use a transaction" unless scenario_class <= Scenarios::Transactional

      @transaction = { on: on, body: body }
      self
    end

    def dependency(env:, plan:, timeout_hold: 2)
      raise DefinitionError, "#{scenario_class.id} does not use a dependency" unless scenario_class == Scenarios::DependencyFailure
      raise DefinitionError, "#{env.inspect} is not a usable variable name" unless usable_env?(env.to_s)
      raise DefinitionError, "timeout_hold must be between 0 and 30 seconds" unless timeout_hold.is_a?(Numeric) && timeout_hold.between?(0.01, 30)

      @dependency = { env: env.to_s, plan: Infrastructure::HttpFixture.validate_plan!(plan), timeout_hold: timeout_hold }
      self
    end

    def timeout(seconds)
      valid = seconds.is_a?(Numeric) && seconds.positive? && seconds <= Configuration::MAX_DURATION
      raise DefinitionError, "timeout must be between 0 and #{Configuration::MAX_DURATION} seconds" unless valid

      @timeout = seconds
      self
    end

    def optional
      @optional = true
      self
    end

    def named(name)
      @label = name.to_s
      self
    end

    def run
      Runner.new(build, config: config).call
    end

    def build
      raise DefinitionError, "#{scenario_class.id} needs a job: call .job(JobClass, *arguments)" unless @target
      raise DefinitionError, "#{scenario_class.id} needs at least one .expect, otherwise it cannot prove anything" if @probes.empty?
      if scenario_class.fault_required? && @fault.nil?
        raise DefinitionError, "#{scenario_class.id} needs .fault(#{scenario_class.fault_types.first.inspect}, checkpoint: :name)"
      end

      spec = Spec.new(
        name: label || "#{scenario_class.id} / #{@target.class_name}", adapter_name: adapter_name, target: @target.dup, fault: @fault,
        probes: @probes.dup.freeze, expected_attempts: @expected_attempts, recovery: @recovery || :automatic,
        transaction: @transaction, dependency: @dependency, timeout: @timeout || config.timeout_seconds, optional: @optional
      )
      spec.scenario = scenario_class.new(spec)
      spec.expected_outcome = @expected_outcome || spec.scenario.default_outcome
      spec.scenario.validate!
      spec.freeze
    end

    private

    def config
      @config || JobGuard.configuration
    end

    def adapter_name
      return :direct if config.execution_mode == :direct_replay

      name = JobGuard.adapter_override || @adapter || config.adapter
      raise DefinitionError, "no adapter selected; pass adapter: or set config.adapter" unless name

      name.to_sym
    end

    def error_name(error)
      return nil if error.nil?
      raise DefinitionError, "error must be an exception class" unless error.is_a?(Class) && error <= StandardError
      raise DefinitionError, "error must be a named exception class" unless error.name

      error.name
    end

    def usable_env?(name)
      name.match?(Configuration::ENV_NAME_FORMAT) && !name.match?(Configuration::RESERVED_ENV)
    end
  end
end
