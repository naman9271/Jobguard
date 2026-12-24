require "optparse"
require "json"

module JobGuard
  module Commands
    class Base
      class << self
        attr_reader :arguments

        def takes(arguments, formats: %w[text json])
          @arguments = arguments
          @formats = formats
        end

        def formats
          @formats || %w[text json]
        end
      end

      def initialize(cli)
        @cli = cli
        @options = { app: Dir.pwd, format: self.class.formats.first, files: [] }
      end

      def call(argv)
        finished = catch(:help) do
          parser.parse!(argv)
          false
        end
        return 0 unless finished == false

        @cli.output_path(@options[:output]) if @options[:output] && !directory_output?
        run(argv)
      end

      private

      def command_name
        self.class.name.split("::").last.downcase
      end

      def parser
        OptionParser.new do |options|
          options.banner = "Usage: jobguard #{command_name} #{self.class.arguments} [options]\n#{CLI::COMMANDS.fetch(command_name)}"
          add_options(options)
          options.on("--format FORMAT", self.class.formats, "Output format: #{self.class.formats.join(", ")}") { |value| @options[:format] = value }
          options.on("--output PATH", "Write the result to a file") { |value| @options[:output] = value }
          options.on("-h", "--help", "Show this help") do
            @cli.out.puts(options)
            throw(:help)
          end
        end
      end

      def add_options(_options); end

      def directory_output?
        false
      end

      def add_report_option(options)
        options.on("--report PATH", "Saved JSON report") { |value| @options[:report] = value }
      end

      def add_only_option(options)
        options.on("--only TEXT", "Only scenarios whose name contains TEXT") { |value| @options[:only] = value }
      end

      def add_project_options(options)
        options.on("--app PATH", "Application root (default: current directory)") { |value| @options[:app] = File.expand_path(value) }
        options.on("--config PATH", "JobGuard configuration file") { |value| @options[:config] = value }
        options.on("--adapter NAME", "Queue adapter to use") { |value| @options[:adapter] = value }
      end

      def usage!(message)
        raise CLI::UsageError, message
      end

      def no_more!(argv)
        usage!("unexpected argument #{argv.first.inspect}") if argv.any?
      end

      def project
        @project ||= Project.new(app: @options[:app], config: @options[:config], adapter: @options[:adapter])
      end

      def report_results(path = @options[:report])
        usage!("pass a saved report with --report") unless path

        results = ReportFile.read(path).results
        results = results.select { |result| result.name.include?(@options[:only]) } if @options[:only]
        usage!("the report has no matching scenario") if results.empty?
        results
      end

      def run_definitions(definitions)
        project.run(definitions) { |error| @cli.report_error(error) }
      end

      def deliver(text)
        if @options[:output]
          @cli.write_output(text, @options[:output])
          @cli.out.puts("Written to #{@options[:output]}")
        else
          @cli.out.write(Redactor.printable(text))
        end
      end

      def json(document)
        "#{JSON.pretty_generate(document)}\n"
      end

      def show(subject)
        deliver(@options[:format] == "json" ? json(subject.to_h) : subject.to_text)
      end
    end
  end
end
