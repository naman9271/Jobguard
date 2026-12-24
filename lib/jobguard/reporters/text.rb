module JobGuard
  module Reporters
    module Text
      LABELS = {
        Status::PASSED => "PASS", Status::FAILED => "FAIL", Status::INCONCLUSIVE => "INCONCLUSIVE",
        Status::UNSUPPORTED => "UNSUPPORTED", Status::INFRASTRUCTURE_ERROR => "ERROR"
      }.freeze

      module_function

      def render(results)
        "#{(results.map { |result| render_one(result) } + [summary(results)]).join("\n\n")}\n"
      end

      def render_one(result)
        return "#{header(result)}\nName: #{Redactor.scrub(result.name)}\n  #{errors(result).join("\n  ")}\n#{verdict(result)}" unless result.scenario

        lines = [header(result), "Scenario: #{result.scenario} / #{result.job_class}"]
        lines << "Name: #{Redactor.scrub(result.name)}" unless result.name == "#{result.scenario} / #{result.job_class}"
        lines << "Run: #{result.run_id} (#{result.duration_ms} ms)"
        lines.concat(body(result).map { |line| "  #{line}" })
        lines << verdict(result)
        lines << "Report: #{result.report_path}" if result.report_path
        lines.join("\n")
      end

      def header(result)
        adapter = result.adapter
        version = [adapter["name"], adapter["version"], adapter["edition"]].compact.join(" ")
        ["JobGuard #{VERSION}", version, result.mode || "not started"].join(" | ")
      end

      def body(result)
        lines = ["Deliveries: #{result.deliveries}, attempts observed: #{result.attempts}, job outcome: #{result.job_outcome || "none"}"]
        lines.concat(result.facts.map { |key, value| "#{key.tr("_", " ").capitalize}: #{fact(value)}" })
        lines.concat(idempotency(result.idempotency), workflow(result.workflow))
        lines.concat(result.assertions.map { |assertion| "#{assertion.passed? ? "ok  " : "FAIL"} #{Redactor.scrub(result.describe(assertion))}" })
        lines.concat(result.violations.map { |violation| "FAIL #{Redactor.scrub(violation)}" })
        lines.concat(missing(result))
        lines.concat(errors(result))
        lines.concat((result.limitations + result.timeline_notes).map { |note| "note: #{Redactor.scrub(note)}" })
        lines << "Cleanup: #{result.cleanup_complete ? "complete" : "FAILED"}"
      end

      def idempotency(section)
        return [] unless section

        counts = %w[attempts requests accepted duplicates distinct_keys].filter_map { |key| "#{key.tr("_", " ")} #{section[key]}" if section[key] }
        ["Idempotency of #{section["kind"]}: #{section["verdict"].tr("_", " ")} (#{counts.join(", ")})"]
      end

      def workflow(section)
        return [] unless section

        section["steps"].map do |step|
          outcomes = step["outcomes"].map { |outcome, count| "#{count} #{outcome}" }.join(", ")
          "Step #{Redactor.scrub(step["job"])}: #{step["observed"]} of #{step["expected"]}#{" (#{outcomes})" unless outcomes.empty?}"
        end
      end

      def errors(result)
        result.errors.map { |error| "#{error["category"]}: #{Redactor.scrub(error["message"], limit: 2000)} (#{error["class"]})" }
      end

      def missing(result)
        result.requirements.reject(&:satisfied).map do |item|
          "missing evidence: #{item.name}#{" (#{Redactor.scrub(item.detail)})" if item.detail}"
        end
      end

      def fact(value)
        case value
        when Hash then value.compact.map { |key, item| "#{key}=#{item}" }.join(" ")
        when nil then "unknown"
        else Redactor.scrub(value)
        end
      end

      def verdict(result)
        explanation = {
          Status::PASSED => "every required observation and invariant held",
          Status::FAILED => "an expectation was violated",
          Status::INCONCLUSIVE => "not enough evidence to decide; this is not a pass",
          Status::UNSUPPORTED => result.optional ? "skipped, marked optional" : "this configuration cannot run the scenario",
          Status::INFRASTRUCTURE_ERROR => "the experiment itself broke; it says nothing about the job"
        }
        "#{LABELS.fetch(result.status)}: #{explanation.fetch(result.status)}"
      end

      def summary(results)
        counts = Status::ALL.filter_map do |status|
          count = results.count { |result| result.status == status }
          "#{count} #{status.to_s.tr("_", " ")}" if count.positive?
        end
        "#{results.size} scenario(s): #{counts.join(", ")}"
      end
    end
  end
end
