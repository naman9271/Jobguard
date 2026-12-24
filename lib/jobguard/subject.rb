module JobGuard
  class Subject
    attr_reader :settings

    def initialize
      @settings = {}
      @expectations = []
      @idempotency = []
    end

    def job(job_class, *args, **kwargs, &resolver)
      @job = [job_class, args, kwargs, resolver]
      self
    end

    def set(**values)
      @settings.merge!(values.transform_keys(&:to_s))
      self
    end

    def expect(name, **comparison, &block)
      @expectations << [name, comparison, block]
      self
    end

    %i[accepted requests keys].each do |part|
      define_method(part) do |&block|
        raise DefinitionError, "#{part} needs a block" unless block

        @idempotency << [part, [], {}, block]
        self
      end
    end

    def after(*checkpoints)
      @idempotency << [:after, checkpoints, {}, nil]
      self
    end

    def path(value)
      @idempotency << [:path, [value], {}, nil]
      self
    end

    def state(name = "local state", **comparison, &block)
      @idempotency << [:state, [name], comparison, block]
      self
    end

    def transaction(on: nil, &body)
      @transaction = [on, body]
      self
    end

    def workflow(&block)
      @workflow = block
      self
    end

    def checks?
      @expectations.any? || @idempotency.any? { |part, *| part == :accepted }
    end

    def accepted_checks
      @idempotency.select { |part, *| part == :accepted }.map(&:last)
    end

    def after_points
      @idempotency.select { |part, *| part == :after }.flat_map { |_, names, *| names.map(&:to_s) }
    end

    def effect_path
      @idempotency.reverse.find { |part, *| part == :path }&.at(1)&.first
    end

    def apply(builder, idempotent: nil, times: 1, completes: true, dependency: false)
      raise DefinitionError, "the block has to name a job with .job(SomeJob, ...)" unless @job

      job_class, args, kwargs, resolver = @job
      builder.job(job_class, *args, **kwargs, &resolver)
      @expectations.each { |name, comparison, block| builder.expect(name, **comparison, &block) }
      if idempotent
        apply_idempotency(builder, idempotent, times)
      else
        apply_plain(builder, completes ? times : 0, dependency)
      end
      builder.transaction(on: @transaction.first, &@transaction.last) if @transaction && builder.scenario_class <= Scenarios::Transactional
      builder.workflow(&@workflow) if @workflow && builder.scenario_class == Scenarios::Workflow
      builder
    end

    private

    def apply_plain(builder, effects, dependency)
      builder.expect("accepted effects", equals: effects) { |seen| seen.accepted_effects(effect_path) } if accepted_checks.empty? && dependency
      accepted_checks.each { |block| builder.expect("accepted effects", equals: effects) { block.call } }
      return if effects.zero?

      @idempotency.each { |part, names, comparison, block| builder.expect(*names, **comparison, &block) if part == :state }
    end

    def apply_idempotency(builder, kind, times)
      builder.idempotent(kind, times: times) do |check|
        @idempotency.each { |part, names, comparison, block| check.public_send(part, *names, **comparison, &block) }
      end
    end
  end
end
