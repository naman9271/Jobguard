require "json"
require "time"

module JobGuard
  module Reporters
    module Json
      REPORT_SCHEMA_VERSION = 1

      module_function

      def render_one(result)
        JSON.pretty_generate(result.to_h)
      end

      def render(results)
        "#{JSON.pretty_generate(document(results))}\n"
      end

      def document(results)
        {
          "schema_version" => REPORT_SCHEMA_VERSION,
          "jobguard_version" => VERSION,
          "generated_at" => Time.now.utc.iso8601(3),
          "exit_code" => Status.exit_code_for(results),
          "summary" => Status::ALL.to_h { |status| [status.to_s, results.count { |result| result.status == status }] },
          "results" => results.map(&:to_h)
        }
      end
    end
  end
end
