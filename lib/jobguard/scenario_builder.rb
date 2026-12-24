module JobGuard
  class ScenarioBuilder
    FaultDefinition = Data.define(:type, :checkpoint, :error_class, :attempt, :drain, :times, :seconds, :job_class) do
      def initialize(type:, checkpoint:, error_class: nil, attempt: nil, drain: false, times: nil, seconds: nil, job_class: nil)
        super
      end
    end

    MAX_DELAY_SECONDS = 60
    MAX_DELIVERIES = 10
    MAX_FAULT_TIMES = 100

    Spec = Struct.new(
      :name, :adapter_name, :target, :faults, :probes, :expected_outcome, :expected_attempts, :recovery,
      :transaction, :dependency, :timeout, :optional, :scenario, :deliveries, :idempotency, :workflow, :source, keyword_init: true
    ) do
      def fault
        faults.first
      end
    end

    EXPECTED_OUTCOMES = %i[completed failed discarded lost not_enqueued any].freeze
    RECOVERIES = %i[automatic manual].freeze

    attr_reader :scenario_class, :label, :source

    def initialize(scenario, adapter: nil, name: nil, config: nil)
      @scenario_class = Scenarios.fetch(scenario)
      @adapter = adapter
      @label = name
      @config = config
      @probes = []
      @faults = []
      @deliveries = { "count" => 1, "concurrent" => false }
      @optional = false
    end

    def job(job_class, *args, **kwargs, &resolver)
      raise DefinitionError, "a scenario tests one job; it already has #{@target.class_name}" if @target

      @target = JobTarget.build(job_class, args, kwargs, resolver)
      self
    end

    def fault(type, checkpoint:, error: nil, attempt: nil, drain: false, times: nil, seconds: nil, job: nil)
      allowed = scenario_class.fault_types
      raise DefinitionError, "#{scenario_class.id} does not take a fault" if allowed.empty?
      raise DefinitionError, "#{scenario_class.id} accepts #{allowed.map(&:inspect).join(", ")}, got #{type.inspect}" unless allowed.include?(type)
      raise DefinitionError, "attempt must be a positive Integer" unless attempt.nil? || (attempt.is_a?(Integer) && attempt.positive?)
      raise DefinitionError, "drain only applies to :terminate_worker" if drain && type != :terminate_worker

      validate_amounts!(type, times, seconds)
      definition = FaultDefinition.new(
        type: type, checkpoint: Faults::Plan.checkpoint_name!(checkpoint), error_class: error_name(error), attempt: attempt, drain: drain,
        times: times, seconds: seconds, job_class: fault_job(job)
      )
      @faults = scenario_class.several_faults? ? @faults + [definition] : [definition]
      self
    end

    def deliveries(count, concurrent: false)
      raise DefinitionError, "#{scenario_class.id} decides the number of deliveries itself" unless scenario_class.repeatable?
      raise DefinitionError, "deliveries must be between 1 and #{MAX_DELIVERIES}" unless count.is_a?(Integer) && count.between?(1, MAX_DELIVERIES)

      @deliveries = { "count" => count, "concurrent" => concurrent ? true : false }
      self
    end

    def idempotent(kind, times: 1)
      raise DefinitionError, "a scenario checks one kind of effect; it already has #{@idempotency.kind.inspect}" if @idempotency

      @idempotency = Idempotency.new(kind, times: times)
      yield @idempotency if block_given?
      self
    end

    def workflow
      raise DefinitionError, "#{scenario_class.id} does not follow other jobs; use scenario(:workflow)" unless scenario_class == Scenarios::Workflow
      raise DefinitionError, "workflow needs a block that describes the steps" unless block_given?

      @workflow = Workflow.new
      yield @workflow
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

    def dependency(env:, plan:, name: nil, timeout_hold: 2, slow_by: 0.5)
      raise DefinitionError, "#{scenario_class.id} does not use a dependency" unless scenario_class.takes_dependency?
      raise DefinitionError, "#{env.inspect} is not a usable variable name" unless usable_env?(env.to_s)
      raise DefinitionError, "timeout_hold must be between 0 and 30 seconds" unless timeout_hold.is_a?(Numeric) && timeout_hold.between?(0.01, 30)

      raise DefinitionError, "slow_by must be between 0 and 30 seconds" unless slow_by.is_a?(Numeric) && slow_by.between?(0.01, 30)

      @dependency = {
        name: dependency_name(name || env), env: env.to_s, plan: Infrastructure::HttpFixture.validate_plan!(plan),
        timeout_hold: timeout_hold, slow_by: slow_by
      }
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

    def defined_in(path)
      @source = path
      self
    end

    def run
      Runner.new(build, config: config).call
    end

    def build
      raise DefinitionError, "#{scenario_class.id} needs a job: call .job(JobClass, *arguments)" unless @target

      probes = all_probes
      if scenario_class.fault_required? && @faults.empty?
        raise DefinitionError, "#{scenario_class.id} needs .fault(#{scenario_class.fault_types.first.inspect}, checkpoint: :name)"
      end

      spec = Spec.new(
        name: label || "#{scenario_class.id} / #{@target.class_name}", adapter_name: adapter_name, target: @target.dup, faults: @faults.dup.freeze,
        probes: probes.freeze, expected_attempts: @expected_attempts, recovery: @recovery || :automatic,
        transaction: @transaction, dependency: @dependency, timeout: @timeout || config.timeout_seconds, optional: @optional,
        deliveries: @deliveries, idempotency: @idempotency, workflow: @workflow, source: @source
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

    def all_probes
      @idempotency&.validate!(dependency: !@dependency.nil?)
      probes = @probes + (@idempotency ? @idempotency.probes : [])
      raise DefinitionError, "#{scenario_class.id} needs at least one .expect, otherwise it cannot prove anything" if probes.empty?

      probes
    end

    def validate_amounts!(type, times, seconds)
      if type == :raise_times
        raise DefinitionError, "raise_times needs times: between 1 and #{MAX_FAULT_TIMES}" unless times.is_a?(Integer) && times.between?(1, MAX_FAULT_TIMES)
      elsif times
        raise DefinitionError, "times only applies to :raise_times"
      end
      if type == :delay
        valid = seconds.is_a?(Numeric) && seconds.positive? && seconds <= MAX_DELAY_SECONDS
        raise DefinitionError, "delay needs seconds: between 0 and #{MAX_DELAY_SECONDS}" unless valid
      elsif seconds
        raise DefinitionError, "seconds only applies to :delay"
      end
    end

    def fault_job(job)
      return nil if job.nil?
      raise DefinitionError, "job: only applies to the workflow scenario" unless scenario_class == Scenarios::Workflow
      raise DefinitionError, "job: must be a named job class" unless job.is_a?(Class) && job.name

      job.name
    end

    def dependency_name(name)
      name.to_s.sub(/_(URL|URI|HOST|ENDPOINT)\z/, "").downcase.gsub(/[^a-z0-9]+/, "-").delete_prefix("-").delete_suffix("-")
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
