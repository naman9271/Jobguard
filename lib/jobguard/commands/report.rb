module JobGuard
  module Commands
    class Report < Base
      takes "report.json", formats: %w[text json junit html]

      private

      def add_options(options)
        add_report_option(options)
        add_only_option(options)
        options.on("--baseline PATH", "Add the changes since this report (html only)") { |value| @options[:baseline] = value }
      end

      def run(argv)
        @options[:report] ||= argv.shift
        no_more!(argv)
        results = report_results
        deliver(render(results))
        Status.exit_code_for(results)
      end

      def render(results)
        return Reporters.render(@options[:format], results) unless @options[:baseline]

        usage!("--baseline needs --format html; use jobguard diff for other formats") unless @options[:format] == "html"
        drift = JobGuard::Drift.new(baseline: ReportFile.read(@options[:baseline]).results, current: results)
        Reporters::Html.render(results, drift: drift)
      end
    end
  end
end
