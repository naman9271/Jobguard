module JobGuard
  module Commands
    class Matrix < Base
      takes "scenarios.rb --adapters sidekiq,solid_queue", formats: %w[text json junit html]

      private

      def add_options(options)
        options.on("--app PATH", "Application root (default: current directory)") { |value| @options[:app] = File.expand_path(value) }
        options.on("--config PATH", "JobGuard configuration file") { |value| @options[:config] = value }
        options.on("--adapters LIST", Array, "Comma separated adapters") { |value| @options[:adapters] = value }
        add_run_options(options)
      end

      def add_run_options(options)
        options.on("--file PATH", "Scenario file, can be repeated") { |value| @options[:files] << value }
        options.on("--pack NAME", "Scenario pack to run") { |value| @options[:pack] = value }
        add_only_option(options)
        options.on("--timeout SECONDS", Float, "Time limit for each adapter (default: 600)") { |value| @options[:timeout] = value }
      end

      def run(argv)
        collect_files(argv)
        usage!("matrix needs --adapters NAME,NAME") unless @options[:adapters]
        matrix = JobGuard::Matrix.new(comparison(@options[:adapters]).call)
        deliver(matrix.render(@options[:format]))
        matrix.exit_code
      end

      def collect_files(argv)
        @options[:files].concat(argv.shift(argv.size))
        usage!("pass a scenario file or --pack") if @options[:files].empty? && @options[:pack].nil?
      end

      def comparison(adapters)
        JobGuard::Comparison.new(
          adapters: adapters, arguments: scenario_arguments, project_arguments: project_arguments, chdir: Dir.pwd, timeout: @options[:timeout] || 600,
          command: [RbConfig.ruby, File.expand_path("../../../exe/jobguard", __dir__)]
        )
      end

      def scenario_arguments
        arguments = @options[:files].flat_map { |file| ["--file", Project.scenario_path(file)] } + project_arguments
        arguments.push("--pack", @options[:pack]) if @options[:pack]
        arguments.push("--only", @options[:only]) if @options[:only]
        arguments
      end

      def project_arguments
        arguments = ["--app", @options[:app]]
        arguments.push("--config", @options[:config]) if @options[:config]
        arguments
      end
    end
  end
end
