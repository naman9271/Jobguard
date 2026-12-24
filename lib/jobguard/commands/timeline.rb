module JobGuard
  module Commands
    class Timeline < Base
      takes "report.json"

      HIDDEN = %w[seq event at_ms source process delivery attempt parent cause link].freeze

      private

      def add_options(options)
        add_report_option(options)
        add_only_option(options)
      end

      def run(argv)
        @options[:report] ||= argv.shift
        no_more!(argv)
        results = report_results
        document = results.map do |result|
          { "scenario" => result.name, "status" => result.status.to_s, "notes" => result.timeline_notes, "events" => result.timeline }
        end
        deliver(@options[:format] == "json" ? json({ "schema_version" => 1, "timelines" => document }) : results.map { |result| describe(result) }.join("\n"))
        0
      end

      def describe(result)
        lines = ["#{result.name} [#{result.adapter["name"]}]: #{result.status.to_s.tr("_", " ")}"]
        result.timeline.each { |event| lines << line(event) }
        lines.concat(result.reasons.map { |reason| "  because: #{reason}" })
        lines.concat(result.timeline_notes.map { |note| "  note: #{note}" })
        "#{Redactor.scrub(lines.join("\n"), limit: 1_000_000)}\n"
      end

      def line(event)
        place = [("delivery #{event["delivery"]}" if event["delivery"]), ("attempt #{event["attempt"]}" if event["attempt"])].compact.join(" ")
        details = event.except(*HIDDEN).map { |key, value| "#{key}=#{value}" }.join(" ")
        cause = "<- ##{event["cause"]}#{" (inferred)" if event["link"] == "inferred"}" if event["cause"]
        head = ["  ##{event["seq"]}".ljust(7), "#{event["at_ms"]} ms".rjust(10), "  process #{event["process"]}  ", event["event"].ljust(23)].join
        "#{head}#{[place, details, cause].compact.reject(&:empty?).join(" ")}".rstrip
      end
    end
  end
end
