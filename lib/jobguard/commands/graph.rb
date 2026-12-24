module JobGuard
  module Commands
    class Graph < Base
      takes "--report report.json", formats: %w[text json dot]

      private

      def add_options(options)
        add_report_option(options)
        add_only_option(options)
      end

      def run(argv)
        @options[:report] ||= argv.shift
        no_more!(argv)
        graph = JobGuard::Graph.new(report_results)
        @options[:format] == "dot" ? deliver(graph.to_dot) : show(graph)
        0
      end
    end
  end
end
