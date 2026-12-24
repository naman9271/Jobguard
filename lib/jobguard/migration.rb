module JobGuard
  class Migration
    ESSENTIAL = %w[
      duplicate_replay retry_after_failure retry_exhaustion concurrent_replay transaction_commit transaction_rollback worker_interrupt
    ].freeze
    ADVICE = {
      "duplicate_effects" => "Make the job idempotent before moving: use a key that stays the same across attempts, and a unique index or a provider key.",
      "broken_retry" => "Declare retries with retry_on. Retries that the old backend added by itself do not move with the job.",
      "transaction_behaviour" => "Check enqueue_after_transaction_commit and whether the queue shares the application database.",
      "invariant_violated" => "Fix the job on the new backend first; the invariant holds on the old one.",
      "expectation_violated" => "Decide which behaviour is right, then change the job or the expectation.",
      "retry_mechanism" => "Move retry settings from the old backend into retry_on, then run the scenario again.",
      "more_attempts" => "Compare the retry settings. The new backend may add its own retries on top of retry_on.",
      "job_outcome" => "Decide who handles jobs that end differently, for example failed jobs that nobody retries.",
      "evidence_lost" => "Find out why the scenario gives no answer on the new backend before relying on it.",
      "missing_scenario" => "Run the same scenario file on both backends.",
      "slower" => "Compare polling intervals and concurrency."
    }.freeze

    attr_reader :from, :to

    def initialize(comparison, from:, to:)
      @comparison = comparison
      @matrix = Matrix.new(comparison)
      @from = from
      @to = to
      @drift = Drift.new(baseline: @matrix.results.fetch(from), current: @matrix.results.fetch(to), match_adapter: false)
      @retries = [from, to].to_h { |adapter| [adapter, policies(adapter)] }
      @capabilities = [from, to].to_h { |adapter| [adapter, comparison.query(adapter, "capabilities", *comparison.project_arguments)] }
    end

    def risks
      @drift.level(:regression) + @drift.level(:warning)
    end

    def unsupported
      return ["the capabilities of #{to} could not be read"] unless @capabilities[to]

      @capabilities[to].fetch("scenarios").reject { |item| item["supported"] }.map { |item| "#{item["scenario"]}: #{item["note"]}" }
    end

    def configuration
      before = @retries[from]
      after = @retries[to]
      return ["the retry settings could not be read on both backends"] unless before && after

      after.flat_map do |job|
        old = before.find { |item| item["job"] == job["job"] }
        old ? setting_changes(old, job) : []
      end
    end

    def remaining
      list = [from, to].flat_map { |adapter| undecided(adapter).map { |scenario| "#{scenario} was not decided on #{adapter}" } }
      list += @drift.level(:unverified).map { |change| "#{change.scenario}: #{change.detail}" }
      list + ["Jobs that are already waiting in #{from}, schedules, monitoring and worker settings are not part of this assessment."]
    end

    def advice
      (risks + @drift.level(:unverified)).map(&:kind).uniq.filter_map { |kind| ADVICE[kind] }
    end

    def exit_code
      return 2 if @comparison.runs.any?(&:error)
      return 1 if @drift.level(:regression).any?

      failed? ? 1 : unproven_code
    end

    def to_h
      {
        "schema_version" => 1, "format" => "jobguard-migration", "from" => from, "to" => to, "exit_code" => exit_code,
        "behaviours" => differences, "risks" => risks.map(&:to_h), "failed_on_target" => failures, "unsupported" => unsupported,
        "configuration" => configuration, "advice" => advice, "remaining" => remaining, "runs" => @matrix.to_h
      }
    end

    def to_text
      lines = ["JobGuard #{VERSION} | moving from #{from} to #{to}", "Nothing was migrated. This compares what the same scenarios did on both backends."]
      @comparison.runs.select(&:error).each { |run| lines << "#{run.adapter}: #{run.error}" }
      add(lines, "Observed differences", differences.map do |row|
        "#{row["name"]}: #{row["values"].map do |adapter, value|
          "#{adapter} #{value}"
        end.join(" | ")}"
      end)
      add(lines, "Risks", risks.map { |change| "#{change.scenario}: #{change.kind.tr("_", " ")}, #{change.detail}" })
      add(lines, "Fails on #{to}", failures)
      add(lines, "Not supported on #{to}", unsupported)
      add(lines, "Settings to look at", configuration)
      add(lines, "Suggested next steps", advice)
      add(lines, "Still to verify", remaining)
      "#{Redactor.scrub(lines.join("\n"), limit: 1_000_000)}\n"
    end

    private

    def policies(adapter)
      jobs = @matrix.results.values.flatten.filter_map(&:job_class).uniq
      return [] if jobs.empty?

      @comparison.query(adapter, "retries", *@comparison.project_arguments, *jobs.flat_map { |job| ["--job", job] })&.fetch("jobs", nil)
    end

    def differences
      @matrix.behaviours.select { |row| row["values"].values.uniq.size > 1 }
    end

    def failures
      @matrix.results.fetch(to).select(&:failed?).map { |result| "#{result.name}: #{result.reasons.first}" }
    end

    def undecided(adapter)
      ESSENTIAL - @matrix.results.fetch(adapter).select { |result| Drift::DECIDED.include?(result.status) }.map(&:scenario)
    end

    def failed?
      failures.any?
    end

    def unproven_code
      open = @matrix.results.values.flatten.reject { |result| Drift::DECIDED.include?(result.status) || result.skipped? }
      @drift.level(:unverified).any? || open.any? || [from, to].any? { |adapter| undecided(adapter).any? } ? 3 : 0
    end

    def setting_changes(old, new)
      found = []
      found << "#{new["job"]}: up to #{old["max_attempts"]} attempts on #{from}, #{new["max_attempts"]} on #{to}" if old["max_attempts"] != new["max_attempts"]
      fresh = new["findings"].reject { |item| old["findings"].any? { |other| other["kind"] == item["kind"] } }
      found + fresh.map { |item| "#{new["job"]}: #{item["detail"]}" }
    end

    def add(lines, title, items)
      lines.push("", title)
      lines.concat(items.empty? ? ["  none"] : items.map { |item| "  #{item}" })
    end
  end
end
