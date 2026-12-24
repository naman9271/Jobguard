module JobGuard
  module Commands
    class Impact < Base
      takes "--report report.json --dependency NAME"

      private

      def add_options(options)
        add_report_option(options)
        options.on("--dependency NAME", "Dependency, queue, resource or job class") { |value| @options[:name] = value }
      end

      def run(argv)
        @options[:report] ||= argv.shift
        no_more!(argv)
        usage!("impact needs --dependency") unless @options[:name]
        show(JobGuard::Impact.new(report_results, @options[:name]))
        0
      end
    end
  end
end
