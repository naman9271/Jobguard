module JobGuard
  class WorkflowReport
    def initialize(workflow:, session:, settled:)
      @workflow = workflow
      @session = session
      @settled = settled
      @children = session.children
      @by_job = @children.group_by(&:job_class)
      @by_id = @children.to_h { |child| [child.id, child] }
      @names = (session.deliveries.map { |handle| [handle.id, session.target.class_name] } + @children.map { |child| [child.id, child.job_class] }).to_h
    end

    def violations
      steps = @workflow.steps.flat_map { |step| count_problems(step) + outcome_problems(step) + origin_problems(step) + order_problems(step) }
      steps + unexpected.map { |job, count| "#{job} was enqueued #{count} time(s) but is not part of the workflow" }
    end

    def unfinished
      @children.reject { |child| @session.child_outcomes.key?(child.id) }.map(&:job_class)
    end

    def unknown_origins
      @workflow.steps.reject { |step| step.from.empty? }.flat_map { |step| jobs_of(step) }.reject(&:parent_id).map(&:job_class)
    end

    def to_h
      {
        "settled" => @settled,
        "steps" => @workflow.steps.map do |step|
          jobs = jobs_of(step)
          {
            "job" => step.job, "expected" => step.times, "observed" => jobs.size, "optional" => step.optional, "from" => step.from, "after" => step.after,
            "uses" => step.uses, "outcomes" => jobs.map { |child| outcome_of(child).to_s }.tally
          }
        end,
        "unexpected" => unexpected
      }
    end

    private

    def jobs_of(step)
      @by_job.fetch(step.job, [])
    end

    def outcome_of(child)
      @session.child_outcomes.fetch(child.id, :unresolved)
    end

    def unexpected
      @by_job.reject { |job, _| @workflow.allows?(job) }.transform_values(&:size)
    end

    def count_problems(step)
      count = jobs_of(step).size
      return ["#{step.job} was enqueued #{count} time(s), expected #{step.times}"] if count > step.times
      return [] if count == step.times || !@settled || (step.optional && count.zero?)

      ["#{step.job} was enqueued #{count} time(s), expected #{step.times}"]
    end

    def outcome_problems(step)
      wrong = jobs_of(step).map { |child| outcome_of(child) }.reject { |outcome| [step.outcome, :unresolved].include?(outcome) }
      return wrong.count(:missing).then { |count| count.zero? ? [] : ["#{step.job} disappeared #{count} time(s) before it ran"] } if step.outcome == :any

      wrong.tally.map { |outcome, count| "#{step.job} ended as #{outcome} #{count} time(s), expected #{step.outcome}" }
    end

    def origin_problems(step)
      return [] if step.from.empty?

      strangers = jobs_of(step).select(&:parent_id).map { |child| @names[child.parent_id] }.reject { |parent| step.from.include?(parent) }
      strangers.tally.map { |parent, count| "#{step.job} was enqueued #{count} time(s) by #{parent}, expected #{step.from.join(" or ")}" }
    end

    def order_problems(step)
      step.after.filter_map do |required|
        early = jobs_of(step).select { |child| early?(child, required) }
        next if early.empty?

        hint = "; #{required} enqueued it while it was still running" if early.any? { |child| @names[child.parent_id] == required }
        "#{step.job} started #{early.size} time(s) before #{required} had finished#{hint}"
      end
    end

    def early?(child, required)
      started = attempts(child.id).first&.started_index
      return false unless started

      predecessors(child, required).any? do |id|
        last = attempts(id).last
        next false if last.nil? || last.abandoned?

        last.running? || last.ended_index > (id == child.parent_id ? child.index : started)
      end
    end

    def predecessors(child, required)
      all = @names.select { |_, name| name == required }.keys - [child.id]
      own = ancestors(child).find { |id| all.include?(id) }
      own && (root?(own) || @by_job.fetch(child.job_class).size >= all.size) ? [own] : all
    end

    def ancestors(child)
      found = []
      while child&.parent_id && !found.include?(child.parent_id)
        found << child.parent_id
        child = @by_id[child.parent_id]
      end
      found
    end

    def root?(id)
      !@by_id.key?(id)
    end

    def attempts(id)
      @session.attempt_log.attempts(id)
    end
  end
end
