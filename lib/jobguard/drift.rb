require "json"

module JobGuard
  class Drift
    Change = Data.define(:scenario, :adapter, :kind, :level, :detail) do
      def to_h
        { "scenario" => scenario, "adapter" => adapter, "kind" => kind, "level" => level.to_s, "detail" => Redactor.scrub(detail) }
      end
    end

    LEVELS = %i[regression unverified warning improvement info].freeze
    DECIDED = [Status::PASSED, Status::FAILED].freeze
    TRANSACTION_FACTS = %w[queued_before_transaction_end enqueue_after_transaction_commit queue_topology].freeze
    CONTEXT = {
      "adapter version" => ->(result) { result.adapter["version"] }, "ruby" => ->(result) { result.environment["ruby"] },
      "rails" => ->(result) { result.environment["rails"] }, "platform" => ->(result) { result.environment["platform"] },
      "configuration" => ->(result) { result.fingerprint&.fetch("configuration", nil) }, "revision" => ->(result) { result.fingerprint&.fetch("revision", nil) }
    }.freeze
    MINIMUM_SLOWDOWN_MS = 1000

    attr_reader :changes

    def initialize(baseline:, current:, max_slowdown: 2.0, match_adapter: true)
      raise ConfigurationError, "max_slowdown must be greater than 1" unless max_slowdown.is_a?(Numeric) && max_slowdown > 1

      @baseline = baseline
      @current = current
      @max_slowdown = max_slowdown
      @match_adapter = match_adapter
      @changes = pairs.flat_map { |before, after| Comparison.new(before, after, max_slowdown).changes }
    end

    def level(name)
      changes.select { |change| change.level == name }
    end

    def exit_code(strict: false, allow_unverified: false)
      return 1 if level(:regression).any? || (strict && level(:warning).any?)
      return 3 if level(:unverified).any? && !allow_unverified

      0
    end

    def context
      CONTEXT.filter_map do |name, reader|
        values = [@baseline, @current].map { |results| results.filter_map(&reader).uniq.sort }
        { "field" => name, "baseline" => values.first, "current" => values.last } if values.first != values.last
      end
    end

    def to_h(**)
      {
        "schema_version" => 1, "format" => "jobguard-drift", "jobguard_version" => VERSION, "exit_code" => exit_code(**),
        "scenarios" => { "baseline" => @baseline.size, "current" => @current.size },
        "summary" => LEVELS.to_h { |name| [name.to_s, level(name).size] }, "context" => context, "changes" => changes.map(&:to_h)
      }
    end

    def to_text
      lines = ["JobGuard #{VERSION} | drift of #{@current.size} scenario(s) against #{@baseline.size} in the baseline"]
      context.each { |item| lines << "  #{item["field"]}: #{listed(item["baseline"])} -> #{listed(item["current"])}" }
      LEVELS.each do |name|
        found = level(name)
        next if found.empty?

        lines.push("", "#{name.to_s.capitalize} (#{found.size})")
        found.each do |change|
          lines << "  #{Redactor.scrub(change.scenario)} [#{change.adapter}] #{change.kind.tr("_", " ")}: #{Redactor.scrub(change.detail)}"
        end
      end
      lines.push("", verdict)
      "#{lines.join("\n")}\n"
    end

    def verdict
      return "Reliability got worse since the baseline." if level(:regression).any?
      return "No regression was found, but some behaviour could not be confirmed again. This is not a pass." if level(:unverified).any?

      "No regression was found in the scenarios that both reports contain."
    end

    private

    def listed(values)
      values.empty? ? "unknown" : values.join(", ")
    end

    def pairs
      before = keyed(@baseline)
      after = keyed(@current)
      (before.keys | after.keys).map { |key| [before[key], after[key]] }
    end

    def keyed(results)
      seen = Hash.new(0)
      results.to_h do |result|
        key = @match_adapter ? [result.name, result.adapter["name"]] : [result.name]
        [key + [seen[key] += 1], result]
      end
    end

    class Comparison
      def initialize(before, after, max_slowdown)
        @before = before
        @after = after
        @max_slowdown = max_slowdown
      end

      def changes
        return [appeared] unless @before
        return [change("missing_scenario", :unverified, "it was #{words(@before)} in the baseline and is not in the current report")] unless @after

        [*status_changes, *definition_changes, *behaviour_changes].compact
      end

      private

      def change(kind, level, detail)
        source = @after || @before
        Change.new(scenario: source.name, adapter: source.adapter["name"], kind: kind, level: level, detail: detail)
      end

      def words(result)
        result.status.to_s.tr("_", " ")
      end

      def appeared
        return change("new_scenario_failed", :regression, @after.reasons.first || "it failed") if @after.failed?
        return change("new_scenario_undecided", :unverified, undecided("it has no baseline")) unless settled?

        change("new_scenario", :info, "it is #{words(@after)} and has no baseline")
      end

      def settled?
        DECIDED.include?(@after.status) || @after.skipped?
      end

      def undecided(before)
        "#{before} and is now #{words(@after)}: #{@after.reasons.first || "no reason was recorded"}"
      end

      def status_changes
        return [lost_evidence] if DECIDED.include?(@before.status) && !DECIDED.include?(@after.status)
        return [change("still_undecided", :unverified, undecided("it was #{words(@before)} in the baseline"))] unless settled?
        return failures if @after.failed?
        return [] if @before.passed? || !@after.passed?

        [recovered]
      end

      def lost_evidence
        detail = @after.reasons.first || "no reason was recorded"
        return change("failure_not_rechecked", :unverified, "it failed in the baseline and is now #{words(@after)}: #{detail}") if @before.failed?

        change("evidence_lost", :unverified, "it passed in the baseline and is now #{words(@after)}: #{detail}")
      end

      def recovered
        if weaker.any?
          return change("weaker_definition", :unverified, "it was #{words(@before)} and passes now, but the scenario itself changed: #{weaker.join("; ")}")
        end

        change("recovered", :improvement, "it was #{words(@before)} and passes now")
      end

      def failures
        known = @before.failed? ? problems(@before) : {}
        fresh = problems(@after).except(*known.keys)
        found = fresh.map { |key, detail| change(kind_of(key), :regression, detail) }
        found += problems(@after).slice(*known.keys).filter_map { |key, detail| worse(key, known[key], detail) }
        gone = @before.failed? ? known.keys - problems(@after).keys : []
        found + gone.select { |key| still_checked?(key) }.map { |key| change("invariant_restored", :improvement, "#{key.last} holds again") }
      end

      def worse(key, before, after)
        return if before == after

        was, now = [before, after].map { |text| off_by(key, text, before.equal?(text) ? @before : @after) }
        return change("failure_changed", :warning, "#{after}; before: #{before}") if was.nil? || now.nil? || (was.abs >= now.abs && (was * now).positive?)

        change("got_worse", :regression, "#{after}; before: #{before}")
      end

      def off_by(key, text, result)
        if key.first == :invariant
          item = result.assertions.find { |assertion| assertion.name == key.last }
          values = [item.actual, item.expected]
        else
          values = text.scan(/\d+/).last(2).map(&:to_i)
        end
        values.first - values.last if values.size == 2 && values.all?(Integer)
      end

      def problems(result)
        failed = result.assertions.reject(&:passed?).to_h { |item| [[:invariant, item.name], result.describe(item)] }
        failed.merge(result.violations.to_h { |text| [[:violation, text.gsub(/\d+/, "#")], text] })
      end

      def still_checked?(key)
        key.first == :violation || @after.assertions.any? { |item| item.name == key.last && item.passed? }
      end

      def kind_of(key)
        return "duplicate_effects" if key.first == :invariant && too_many?(key.last)
        return "transaction_behaviour" if @after.scenario.to_s.start_with?("transaction_")
        return "broken_retry" if @before.attempts > @after.attempts && @after.job_outcome.to_s != @before.job_outcome.to_s

        key.first == :invariant ? "invariant_violated" : "expectation_violated"
      end

      def too_many?(name)
        item = @after.assertions.find { |assertion| assertion.name == name }
        item.comparator.to_s == "equals" && item.actual.is_a?(Integer) && item.expected.is_a?(Integer) && item.actual > item.expected && item.expected.positive?
      end

      def definition_changes
        return [] unless @before.definition && @after.definition

        removed = expectations(@before).keys - expectations(@after).keys
        found = removed.map { |name| change("expectation_removed", :unverified, "#{name.inspect} is no longer checked") }
        rest = weaker - removed.map { |name| "#{name.inspect} was removed" }
        level = rest == ["timeout seconds changed"] ? :warning : :unverified
        found << change("definition_changed", level, rest.join("; ")) if rest.any?
        found
      end

      def weaker
        @weaker ||= begin
          before = @before.definition
          after = @after.definition
          before && after ? expectation_changes + (before.keys & after.keys).filter_map { |key| setting_change(key, before[key], after[key]) } : []
        end
      end

      def setting_change(key, before, after)
        return if key == "expectations" || before == after

        "#{key.tr("_", " ")} changed"
      end

      def expectation_changes
        after = expectations(@after)
        expectations(@before).filter_map do |name, expected|
          next "#{name.inspect} was removed" unless after.key?(name)

          "#{name.inspect} now expects #{after[name].join(" ")} instead of #{expected.join(" ")}" if after[name] != expected
        end
      end

      def expectations(result)
        result.definition.fetch("expectations", []).to_h { |item| [item["name"], [item["comparator"].tr("_", " "), item["expected"].inspect]] }
      end

      def behaviour_changes
        return [] unless DECIDED.include?(@before.status) && DECIDED.include?(@after.status)

        [attempts, mechanism, outcome, slower, *transactions]
      end

      def attempts
        return unless @after.attempts > @before.attempts

        change("more_attempts", :warning, "#{@before.attempts} attempt(s) before, #{@after.attempts} now")
      end

      def mechanism
        values = [@before, @after].map { |result| result.facts["retry_mechanism"] }
        change("retry_mechanism", :warning, "retried by #{values.first || "nothing"} before, by #{values.last || "nothing"} now") if values.uniq.size > 1
      end

      def outcome
        values = [@before, @after].map { |result| result.job_outcome.to_s }
        change("job_outcome", :warning, "the job ended as #{values.first} before, as #{values.last} now") if values.uniq.size > 1
      end

      def slower
        before = @before.duration_ms
        after = @after.duration_ms
        return unless after > before * @max_slowdown && after - before > MINIMUM_SLOWDOWN_MS

        change("slower", :warning, "#{before} ms before, #{after} ms now")
      end

      def transactions
        TRANSACTION_FACTS.filter_map do |fact|
          values = [@before, @after].map { |result| result.facts[fact] }
          change("transaction_behaviour", :warning, "#{fact.tr("_", " ")}: #{values.first.inspect} before, #{values.last.inspect} now") if values.uniq.size > 1
        end
      end
    end
  end
end
