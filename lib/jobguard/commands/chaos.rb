module JobGuard
  module Commands
    class Chaos < Base
      takes "scenarios.rb"

      private

      def add_options(options)
        add_project_options(options)
        add_only_option(options)
        options.on("--seed NUMBER", Integer, "Seed for the selection (default: 1)") { |value| @options[:seed] = value }
        options.on("--max-scenarios COUNT", Integer, "Cases per experiment (default: 20)") { |value| @options[:max] = value }
        options.on("--max-seconds SECONDS", Float, "Time limit per experiment (default: 600)") { |value| @options[:seconds] = value }
        options.on("--max-failures COUNT", Integer, "Stop after this many failures (default: 3)") { |value| @options[:failures] = value }
        options.on("--case ID", "Run one case of an earlier run again") { |value| @options[:case] = value }
        options.on("--list", "Show the planned cases without running them") { @options[:list] = true }
        options.on("--no-minimize", "Do not look for a smaller failing case") { @options[:minimize] = false }
        options.on("--save PATH", "Also save the results as a JSON report") { |value| @options[:save] = value }
      end

      def run(argv)
        files = @options[:files] + argv.shift(argv.size)
        usage!("chaos needs a scenario file") if files.empty?
        @cli.output_path(@options[:save]) if @options[:save]
        project.define(files)
        experiments = selected.map { |definition| JobGuard::Chaos.new(definition, **limits) }
        return list(experiments) if @options[:list]

        experiments.each { |experiment| experiment.call(only: @options[:case]) }
        results = experiments.flat_map(&:results)
        @cli.write_output(Reporters::Json.render(results), @options[:save]) if @options[:save]
        code = Status.combine(experiments.map(&:exit_code))
        document = { "schema_version" => 1, "format" => "jobguard-chaos", "exit_code" => code, "experiments" => experiments.map(&:to_h) }
        deliver(@options[:format] == "json" ? json(document) : "#{experiments.map(&:to_text).join("\n\n")}\n")
        code
      end

      def selected
        found = JobGuard.experiments
        found = found.select { |item| item.name.include?(@options[:only]) } if @options[:only]
        usage!("no experiment matched; define one with JobGuard.chaos(\"name\") { |experiment| ... }") if found.empty?
        found
      end

      def limits
        {
          seed: @options[:seed] || 1, max_scenarios: @options[:max] || 20, max_seconds: @options[:seconds] || 600, max_failures: @options[:failures] || 3,
          minimize: @options.fetch(:minimize, true)
        }
      end

      def list(experiments)
        deliver("#{experiments.map { |item| ([item.to_text] + item.plan.map { |entry| "  #{entry.id} #{entry.label}" }).join("\n") }.join("\n\n")}\n")
        0
      end
    end
  end
end
