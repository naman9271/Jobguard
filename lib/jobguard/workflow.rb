module JobGuard
  class Workflow
    Step = Data.define(:job, :times, :from, :after, :outcome, :optional, :uses) do
      def to_h
        { "job" => job, "times" => times, "from" => from, "after" => after, "outcome" => outcome.to_s, "optional" => optional, "uses" => uses }
      end
    end

    STEP_OUTCOMES = %i[completed failed discarded any].freeze
    MAX_CONCURRENCY = 10

    attr_reader :steps, :forbidden, :threads

    def initialize
      @steps = []
      @forbidden = []
      @others = false
      @threads = 2
    end

    def step(job, times: 1, from: [], after: [], outcome: :completed, optional: false, uses: [])
      name = job_name(job)
      raise DefinitionError, "#{name} is already part of the workflow" if find(name)
      raise DefinitionError, "times must be a positive Integer" unless times.is_a?(Integer) && times.positive?
      raise DefinitionError, "a step can end as #{STEP_OUTCOMES.join(", ")}" unless STEP_OUTCOMES.include?(outcome)

      @steps << Step.new(
        job: name, times: times, from: Array(from).map { |item| job_name(item) }, after: Array(after).map { |item| job_name(item) },
        outcome: outcome, optional: optional ? true : false, uses: Array(uses).map(&:to_s)
      )
      self
    end

    def forbid(*jobs)
      @forbidden.concat(jobs.map { |job| job_name(job) })
      self
    end

    def allow_other_jobs
      @others = true
      self
    end

    def concurrency(threads)
      valid = threads.is_a?(Integer) && threads.between?(1, MAX_CONCURRENCY)
      raise DefinitionError, "concurrency must be between 1 and #{MAX_CONCURRENCY}" unless valid

      @threads = threads
      self
    end

    def allows?(name)
      !forbidden.include?(name) && (@others || !find(name).nil?)
    end

    def find(name)
      steps.find { |step| step.job == name }
    end

    def validate!(root)
      raise DefinitionError, "a workflow needs at least one step or a forbidden job" if steps.empty? && forbidden.empty?

      both = forbidden & steps.map(&:job)
      raise DefinitionError, "#{both.join(", ")} cannot be a step and forbidden" if both.any?

      known = steps.map(&:job) + [root]
      unknown = steps.flat_map { |step| step.from + step.after }.uniq - known
      raise DefinitionError, "the workflow refers to #{unknown.join(", ")}, which is not one of its steps" if unknown.any?

      verify_order!
    end

    def to_h
      { "steps" => steps.map(&:to_h), "forbidden" => forbidden, "other_jobs" => @others, "concurrency" => threads }
    end

    private

    def job_name(job)
      name = job.is_a?(Class) ? job.name : job
      return name if name.is_a?(String) && name.match?(/\A[A-Z]\w*(::[A-Z]\w*)*\z/)

      raise DefinitionError, "a workflow step needs a named job class, got #{job.inspect}"
    end

    def verify_order!
      waiting = steps.to_h { |step| [step.job, step.after] }
      until waiting.empty?
        ready = waiting.reject { |_, after| after.intersect?(waiting.keys) }.keys
        raise DefinitionError, "the steps #{waiting.keys.join(", ")} wait for each other" if ready.empty?

        ready.each { |name| waiting.delete(name) }
      end
    end
  end
end
