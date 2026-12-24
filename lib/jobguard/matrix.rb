module JobGuard
  class Matrix
    NOT_TESTED = "not tested".freeze

    BEHAVIOURS = {
      "worker execution" => [nil, lambda { |result|
        "ran in a separate process" if %w[real_worker recovery_experiment].include?(result.mode) && result.attempts.positive?
      }],
      "duplicate delivery" => ["duplicate_replay", ->(result) { "#{result.attempts} attempts for #{result.deliveries} deliveries" }],
      "automatic retry" => ["retry_after_failure", ->(result) { "by #{result.facts["retry_mechanism"] || "nothing"}, #{result.attempts} attempts" }],
      "retry exhaustion" => ["retry_exhaustion", ->(result) { "#{result.job_outcome} after #{result.attempts} attempts" }],
      "delayed execution" => [nil, ->(result) { Matrix.delay(result) }],
      "concurrent execution" => ["concurrent_replay", lambda { |result|
        "#{result.facts["overlapping_attempts"].to_i} attempts met in #{result.facts["overlapping_processes"].to_i} processes"
      }],
      "enqueue before a commit" => ["transaction_commit", ->(result) { Matrix.visibility(result) }],
      "enqueue and a rollback" => ["transaction_rollback", lambda { |result|
        result.job_outcome.to_s == "not_enqueued" ? "nothing was enqueued" : "the job was #{result.job_outcome}"
      }],
      "graceful stop" => ["worker_interrupt", ->(result) { Matrix.recovery(result) }],
      "killed worker" => ["hard_kill", ->(result) { Matrix.recovery(result) }],
      "discarded job" => [nil, ->(result) { "ended as discarded" if result.job_outcome.to_s == "discarded" }],
      "followed jobs" => ["workflow", lambda { |result|
        "#{result.lineage.count do |job|
          job["parent"]
        end} enqueued, #{result.workflow&.fetch("settled") ? "all" : "not all"} finished"
      }]
    }.freeze

    class << self
      def delay(result)
        waits = result.timeline.filter_map { |event| event["wait"] if event["event"] == "retry_observed" }
        "a retry ran after about #{waits.max.round} s" if waits.any?(&:positive?) && result.attempts > 1
      end

      def visibility(result)
        result.facts["queued_before_transaction_end"] ? "visible before the commit" : "hidden until the commit"
      end

      def recovery(result)
        "#{result.facts["outcome_after_interruption"] || "unknown"}, recovery #{result.facts["recovery"] || "unknown"}"
      end
    end

    attr_reader :comparison

    def initialize(comparison)
      @comparison = comparison
    end

    def results
      @results ||= comparison.runs.to_h { |run| [run.adapter, load(run)] }
    end

    def behaviours
      BEHAVIOURS.map do |name, (scenario, reader)|
        { "name" => name, "values" => results.transform_values { |list| observed(list, scenario, reader) } }
      end
    end

    def exit_code
      comparison.exit_code
    end

    def to_h
      comparison.to_h.merge("format" => "jobguard-matrix", "behaviours" => behaviours)
    end

    def to_text
      lines = [comparison.render("text").chomp, "", "Behaviour"]
      behaviours.each do |row|
        lines << "  #{row["name"]}"
        row["values"].each { |adapter, value| lines << "    #{adapter.ljust(12)} #{Redactor.scrub(value)}" }
      end
      "#{lines.join("\n")}\n"
    end

    def render(format)
      case format
      when "json" then "#{JSON.pretty_generate(to_h)}\n"
      when "junit" then Reporters::Junit.render(results.values.flatten)
      when "html" then Reporters::Html.render(results.values.flatten, matrix: self)
      else to_text
      end
    end

    private

    def load(run)
      return [Result.unavailable(adapter: run.adapter, message: run.error)] if run.error

      ReportFile.new({ "schema_version" => Result::SCHEMA_VERSION, "results" => run.results }, label: run.adapter).results
    end

    def observed(list, scenario, reader)
      relevant = scenario ? list.select { |result| result.scenario == scenario } : list
      decided = relevant.select { |result| Drift::DECIDED.include?(result.status) }
      values = decided.filter_map(&reader).uniq
      return values.join("; ") if values.any?
      return NOT_TESTED if relevant.empty? || scenario.nil?

      "#{relevant.first.status.to_s.tr("_", " ")}: #{relevant.first.reasons.first}"
    end
  end
end
