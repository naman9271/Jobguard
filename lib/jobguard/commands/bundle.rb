module JobGuard
  module Commands
    class Bundle < Base
      takes "--report report.json --output DIRECTORY", formats: %w[text]

      private

      def add_options(options)
        add_report_option(options)
        add_only_option(options)
      end

      def directory_output?
        true
      end

      def run(argv)
        @options[:report] ||= argv.shift
        no_more!(argv)
        usage!("bundle needs --output with a directory") unless @options[:output]
        failures = report_results.reject(&:success?)
        usage!("every matching scenario passed, so there is no failure to bundle") if failures.empty?
        failures.each do |result|
          path = File.join(@options[:output], "#{result.run_id}-#{slug(result)}.json")
          @cli.write_output(JobGuard::Replay.export(result).to_json, path)
          @cli.out.puts("#{result.name}: #{path}")
        end
        0
      end

      def slug(result)
        "#{result.name} #{result.adapter["name"]}".downcase.gsub(/[^a-z0-9]+/, "-").delete_prefix("-")[0, 60].delete_suffix("-")
      end
    end
  end
end
