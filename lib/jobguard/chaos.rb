module JobGuard
  class Chaos
    MAX_SCENARIOS = 500
    MAX_COMBINATIONS = 20_000
    DEFAULTS = { "delivery" => "once", "fault" => "none", "checkpoint" => "none", "dependency" => "ok", "stop" => "none" }.freeze
    FAILURES = { "raise_once" => 1, "raise_twice" => 2, "outage" => 1, "reset" => 1, "lost_response" => 1 }.freeze
    PLANS = { "ok" => %i[ok], "outage" => [503, :ok], "reset" => %i[reset ok], "lost_response" => %i[accept_then_drop ok], "slow" => %i[slow ok] }.freeze
    CASE_NAME = /\[([0-9a-f]{10}): [^\]]+\]\z/
    TRANSACTION_POINTS = %w[before_commit after_commit].freeze

    REPEATED = { true => "failed again when repeated", false => "did not fail again when repeated", nil => "not repeated, the time was up" }.freeze

    Case = Data.define(:settings) do
      def id
        Fingerprint.digest(settings)[0, 10]
      end

      def failures
        settings.values.sum { |value| FAILURES.fetch(value, 0) }
      end

      def pairs
        settings.to_a.combination(2).to_a
      end

      def label
        active = settings.reject { |key, value| DEFAULTS[key] == value }
        active.empty? ? "no fault" : active.map { |key, value| "#{key} #{value.tr("_", " ")}" }.join(", ")
      end
    end

    Entry = Data.define(:item, :result, :confirmed, :minimal) do
      def not_applicable?
        missing = result.requirements.reject(&:satisfied)
        result.inconclusive? && result.errors.empty? && result.violations.empty? && result.assertions.all?(&:passed?) &&
          result.facts["faults_fired"].to_i.positive? && missing.any? && missing.all? { |entry| entry.name.start_with?("raise_times fired at") }
      end

      def to_h
        {
          "case" => item.id, "settings" => item.settings, "status" => not_applicable? ? "not_applicable" : result.status.to_s, "confirmed" => confirmed,
          "minimal" => minimal && { "case" => minimal.id, "settings" => minimal.settings }, "run_id" => result.run_id
        }
      end
    end

    class Experiment < Subject
      attr_reader :points, :budget, :variable, :kind

      def initialize
        super
        @points = %w[before_perform after_perform]
        @budget = 2
      end

      def checkpoints(*names)
        @points = (names.map { |name| Faults::Plan.checkpoint_name!(name) } + @points).uniq
        self
      end

      def transactions
        checkpoints(*TRANSACTION_POINTS)
      end

      def failure_budget(count)
        raise DefinitionError, "failure_budget must be between 1 and 5" unless count.is_a?(Integer) && count.between?(1, 5)

        @budget = count
        self
      end

      def dependency(env:)
        @variable = env
        self
      end

      def idempotent(kind)
        @kind = kind
        self
      end

      def worker_stops
        @stops = true
        self
      end

      def stops?
        @stops ? true : false
      end
    end

    Definition = Data.define(:name, :block) do
      def experiment
        Experiment.new.tap do |experiment|
          block.call(experiment)
          raise DefinitionError, "#{name}: chaos needs .expect or .accepted; without an invariant a failure means nothing" unless experiment.checks?
        end
      end
    end

    attr_reader :entries, :seed, :skipped, :possible, :covered

    def initialize(definition, seed:, max_scenarios: 20, max_seconds: 600, max_failures: 3, minimize: true, clock: Deadline::MONOTONIC)
      raise ConfigurationError, "max_scenarios must be between 1 and #{MAX_SCENARIOS}" unless max_scenarios.between?(1, MAX_SCENARIOS)

      @definition = definition
      @seed = seed
      @max_scenarios = max_scenarios
      @max_failures = max_failures
      @minimize = minimize
      @max_seconds = max_seconds
      @clock = clock
      @entries = []
      @skipped = 0
    end

    def plan
      @plan ||= begin
        combinations = all_cases
        @possible = combinations.flat_map(&:pairs).uniq.size
        chosen = choose(combinations.shuffle(random: Random.new(seed)))
        @covered = chosen.flat_map(&:pairs).uniq.size
        chosen
      end
    end

    def call(only: nil, &runner)
      runner ||= :run.to_proc
      @deadline = Deadline.new(@max_seconds, label: "chaos", clock: @clock)
      @single = !only.nil?
      selected = only ? [all_cases.find { |item| item.id == only } || raise(ConfigurationError, "there is no case #{only} in this experiment")] : plan
      selected.each_with_index do |item, index|
        if @deadline.expired? || failures >= @max_failures
          @skipped = selected.size - index
          @out_of_time = failures < @max_failures
          break
        end
        @entries << examine(item, runner)
        break if index.zero? && only.nil? && !@entries.first.result.success?
      end
      self
    end

    def results
      entries.reject(&:not_applicable?).map(&:result)
    end

    def out_of_time?
      @out_of_time ? true : false
    end

    def exit_code
      code = Status.exit_code_for(results)
      code.zero? && (out_of_time? || results.empty?) ? 3 : code
    end

    def baseline_broken?
      !@single && entries.size == 1 && plan.size > 1 && !entries.first.result.success?
    end

    def to_h
      {
        "name" => @definition.name, "seed" => seed, "planned" => plan.size, "run" => entries.size, "skipped" => skipped, "out_of_time" => out_of_time?,
        "pairs" => { "possible" => possible, "planned" => covered }, "cases" => entries.map(&:to_h)
      }
    end

    def to_text
      plan
      lines = ["#{@definition.name} | seed #{seed} | #{entries.size} of #{plan.size} case(s) run, planned to cover #{covered} of #{possible} setting pairs"]
      entries.each do |entry|
        lines.concat(describe(entry))
      end
      lines << "  Out of time: #{skipped} case(s) were not run. This is not a pass." if out_of_time?
      lines << "  The first case has no fault. It did not pass, so the other cases were not run." if baseline_broken?
      lines.join("\n")
    end

    def build(item)
      experiment = @definition.experiment
      @variable = experiment.variable
      builder = JobGuard.scenario(scenario_for(item))
      experiment.apply(builder, idempotent: repeats?(item, experiment) ? experiment.kind : nil)
      add_settings(builder, item, experiment)
      builder.named("#{@definition.name} [#{item.id}: #{item.label}]")
    end

    private

    def scenario_for(item)
      return :worker_interrupt if item.settings["stop"] == "terminate"

      item.settings == DEFAULTS && !@variable ? :baseline : :fault_injection
    end

    def repeats?(item, experiment)
      settings = item.settings
      return true if settings["delivery"] != "once" || (settings["dependency"] == "lost_response" && experiment.effect_path)

      late = [Repetition::AFTER, *experiment.after_points].include?(settings["checkpoint"])
      late && (settings["stop"] == "terminate" || settings["fault"].start_with?("raise"))
    end

    def describe(entry)
      if entry.not_applicable?
        return ["  #{"N/A".ljust(12)} #{entry.item.id} #{entry.item.label}", "    the job never came back to this point, so a second failure was not possible"]
      end

      lines = ["  #{Reporters::Text::LABELS.fetch(entry.result.status).ljust(12)} #{entry.item.id} #{entry.item.label}"]
      return lines if entry.result.success?

      entry.result.reasons.first(3).each { |reason| lines << "    #{Redactor.scrub(reason)}" }
      lines << "    #{REPEATED.fetch(entry.confirmed)}" if entry.result.failed?
      lines << "    smallest failing case: #{entry.minimal.id} #{entry.minimal.label}" if entry.minimal
      lines
    end

    def add_settings(builder, item, experiment)
      settings = item.settings
      builder.dependency(env: experiment.variable, plan: PLANS.fetch(settings["dependency"])) if experiment.variable
      return builder.fault(:terminate_worker, checkpoint: settings["checkpoint"]).recovery(:manual) if settings["stop"] == "terminate"
      return if settings == DEFAULTS

      add_fault(builder, settings)
      builder.deliveries(2, concurrent: settings["delivery"] == "together") unless settings["delivery"] == "once"
    end

    def add_fault(builder, settings)
      point = settings["checkpoint"]
      case settings["fault"]
      when "raise_once" then builder.fault(:raise_once, checkpoint: point)
      when "raise_twice" then builder.fault(:raise_times, checkpoint: point, times: 2)
      when "delay" then builder.fault(:delay, checkpoint: point, seconds: 0.3)
      end
    end

    def failures
      entries.count { |entry| entry.result.failed? }
    end

    def examine(item, runner)
      result = runner.call(build(item))
      return Entry.new(item: item, result: result, confirmed: nil, minimal: nil) unless result.failed?

      confirmed = @deadline.expired? ? nil : runner.call(build(item)).failed?
      Entry.new(item: item, result: result, confirmed: confirmed, minimal: confirmed && @minimize ? smallest(item, runner) : nil)
    end

    def smallest(item, runner)
      current = item
      DEFAULTS.each_key do |key|
        simpler = simplify(current, key)
        next if simpler.nil? || @deadline.expired?

        current = simpler if runner.call(build(simpler)).failed?
      end
      current
    end

    def simplify(item, key)
      return if key == "checkpoint" || item.settings[key] == DEFAULTS[key]

      settings = item.settings.merge(key => DEFAULTS[key])
      settings = settings.merge("checkpoint" => "none") if settings["fault"] == "none" && settings["stop"] == "none"
      settings == DEFAULTS ? nil : Case.new(settings: settings)
    end

    def all_cases
      @all_cases ||= begin
        dimensions = dimensions_of(@definition.experiment)
        size = dimensions.values.map(&:size).reduce(:*)
        raise DefinitionError, "#{size} combinations are too many; use fewer checkpoints" if size > MAX_COMBINATIONS

        first, *rest = dimensions.values
        first.product(*rest).map { |values| Case.new(settings: dimensions.keys.zip(values).to_h) }.select { |item| valid?(item) }
      end
    end

    def dimensions_of(experiment)
      @budget = experiment.budget
      {
        "delivery" => %w[once twice together], "fault" => %w[none raise_once raise_twice delay], "checkpoint" => ["none"] + experiment.points,
        "dependency" => experiment.variable ? PLANS.keys : ["ok"], "stop" => experiment.stops? ? %w[none terminate] : ["none"]
      }
    end

    def valid?(item)
      settings = item.settings
      placed = settings["checkpoint"] != "none"
      return placed && settings.except("checkpoint", "stop") == DEFAULTS.except("checkpoint", "stop") if settings["stop"] == "terminate"

      placed == (settings["fault"] != "none") && item.failures <= @budget
    end

    def choose(cases)
      start = cases.find { |item| item.settings == DEFAULTS }
      open = cases.flat_map(&:pairs).to_h { |pair| [pair, true] }
      chosen = [start]
      start.pairs.each { |pair| open.delete(pair) }
      while chosen.size < @max_scenarios && open.any?
        best = cases.max_by { |item| item.pairs.count { |pair| open.key?(pair) } }
        best.pairs.each { |pair| open.delete(pair) }
        chosen << best
      end
      chosen
    end
  end
end
