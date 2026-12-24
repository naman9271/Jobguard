module JobGuard
  module Commands
    class Badge < Base
      takes "--report report.json --output badge.svg", formats: %w[svg]

      private

      def add_options(options)
        add_report_option(options)
      end

      def run(argv)
        @options[:report] ||= argv.shift
        no_more!(argv)
        deliver(JobGuard::Badge.new(report_results).to_svg)
        0
      end
    end
  end
end
