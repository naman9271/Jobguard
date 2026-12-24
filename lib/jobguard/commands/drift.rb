module JobGuard
  module Commands
    class Drift < Diff
      takes "--baseline old.json --scenario scenarios.rb", formats: %w[text json html]

      private

      def add_options(options)
        add_baseline_options(options)
        add_project_options(options)
        add_only_option(options)
        options.on("--scenario PATH", "Scenario file, can be repeated") { |value| @options[:files] << value }
        options.on("--save PATH", "Also save the new report, for example as the next baseline") { |value| @options[:save] = value }
      end

      def run(argv)
        no_more!(argv)
        usage!("drift needs --baseline and --scenario") unless @options[:baseline] && @options[:files].any?
        @cli.output_path(@options[:save]) if @options[:save]
        baseline = ReportFile.read(@options[:baseline]).results
        project.define(@options[:files])
        results = run_definitions(project.definitions(only: @options[:only]))
        baseline = baseline.select { |result| result.name.include?(@options[:only]) } if @options[:only]
        report = Reporters::Json.render(results)
        @cli.write_output(report, @options[:save]) if @options[:save]
        compare(baseline, ReportFile.new(JSON.parse(report)).results)
      end
    end
  end
end
