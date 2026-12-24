module JobGuard
  module Reporters
    module Junit
      ESCAPES = { "&" => "&amp;", "<" => "&lt;", ">" => "&gt;", '"' => "&quot;", "'" => "&apos;" }.freeze
      INVALID = /[^\u0009\u000a\u000d\u0020-\ud7ff\ue000-\ufffd\u{10000}-\u{10ffff}]/

      module_function

      def render(results)
        failures = results.count(&:failed?)
        skipped = results.count(&:skipped?)
        errors = results.count { |result| !result.success? && !result.failed? && !result.skipped? }
        attributes = {
          name: "jobguard", tests: results.size, failures: failures, errors: errors, skipped: skipped,
          time: seconds(results.sum(&:duration_ms))
        }
        cases = results.map { |result| testcase(result) }.join
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<testsuites>\n<testsuite#{format_attributes(attributes)}>\n#{cases}</testsuite>\n</testsuites>\n"
      end

      def testcase(result)
        attributes = { classname: "jobguard.#{result.adapter["name"]}.#{result.scenario || "definition"}", name: Redactor.scrub(result.name),
                       time: seconds(result.duration_ms) }
        "<testcase#{format_attributes(attributes)}>#{outcome(result)}</testcase>\n"
      end

      def outcome(result)
        return "" if result.success?

        details = result.reasons.map { |reason| Redactor.scrub(reason) }
        message = details.first || result.status.to_s
        return "<skipped#{format_attributes(message: message)}/>" if result.skipped?

        tag = result.failed? ? "failure" : "error"
        "<#{tag}#{format_attributes(type: result.status, message: message)}>#{escape(details.join("\n"))}</#{tag}>"
      end

      def format_attributes(attributes)
        attributes.map { |name, value| " #{name}=\"#{escape(value.to_s)}\"" }.join
      end

      def escape(text)
        text.encode(Encoding::UTF_8, invalid: :replace, undef: :replace).gsub(INVALID, "?").gsub(/[&<>"']/, ESCAPES)
      end

      def seconds(milliseconds)
        format("%.3f", milliseconds / 1000.0)
      end
    end
  end
end
