module JobGuard
  module Commands
    class Diff < Base
      takes "--baseline old.json --current new.json", formats: %w[text json html]

      private

      def add_options(options)
        add_baseline_options(options)
        options.on("--current PATH", "Newer JSON report") { |value| @options[:current] = value }
      end

      def add_baseline_options(options)
        options.on("--baseline PATH", "Older JSON report") { |value| @options[:baseline] = value }
        options.on("--strict", "Also fail on warnings, such as more attempts") { @options[:strict] = true }
        options.on("--allow-unverified", "Do not fail when evidence is missing") { @options[:allow_unverified] = true }
        options.on("--max-slowdown FACTOR", Float, "Warn when a scenario takes this many times longer (default: 2)") { |value| @options[:slowdown] = value }
      end

      def run(argv)
        no_more!(argv)
        usage!("diff needs --baseline and --current") unless @options[:baseline] && @options[:current]
        compare(ReportFile.read(@options[:baseline]).results, ReportFile.read(@options[:current]).results)
      end

      def compare(baseline, current)
        drift = JobGuard::Drift.new(baseline: baseline, current: current, max_slowdown: @options[:slowdown] || 2.0)
        policy = { strict: @options[:strict] || false, allow_unverified: @options[:allow_unverified] || false }
        case @options[:format]
        when "json" then deliver(json(drift.to_h(**policy)))
        when "html" then deliver(Reporters::Html.render(current, drift: drift))
        else deliver(drift.to_text)
        end
        drift.exit_code(**policy)
      end
    end
  end
end
