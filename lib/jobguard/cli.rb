require "optparse"
require "json"
require "jobguard"

module JobGuard
  class CLI
    DEFAULT_CONFIGS = %w[spec/jobguard/config.rb test/jobguard/config.rb].freeze

    COMMANDS = {
      "doctor" => "Check the environment, endpoints, ownership and queue backend",
      "claim" => "Mark empty, disposable test services as owned by this project",
      "capabilities" => "List the scenarios an adapter supports in this bundle",
      "run" => "Run the scenarios defined in a trusted Ruby file",
      "compare" => "Run the same file once per adapter and show the differences",
      "cleanup" => "Stop workers and clear queues left behind by crashed runs",
      "init" => "Create a starter configuration file",
      "version" => "Print the JobGuard version"
    }.freeze

    CONFIG_TEMPLATE = <<~RUBY.freeze
      JobGuard.configure do |config|
        config.adapter = :sidekiq
        config.timeout_seconds = 30
        config.artifacts_dir = "tmp/jobguard"
        config.allowed_hosts = ["127.0.0.1", "localhost"]
        config.allow_destructive_faults = false
      end
    RUBY

    class UsageError < StandardError; end

    def self.start(argv, **)
      new(**).call(argv.dup)
    end

    def initialize(out: $stdout, err: $stderr, input: $stdin)
      @out = out
      @err = err
      @input = input
    end

    def call(argv)
      command = argv.shift
      return usage(0) if command.nil? || %w[help --help -h].include?(command)
      return version if %w[version --version -v].include?(command)
      raise UsageError, "unknown command #{command.inspect}" unless COMMANDS.key?(command)

      @options = { app: Dir.pwd, format: "text", files: [] }
      return 0 if help_requested?(command, argv)
      raise UsageError, "unexpected argument #{argv.first.inspect}" if argv.any?

      public_send(:"command_#{command}")
    rescue UsageError, OptionParser::ParseError => e
      @err.puts("jobguard: #{e.message}", "Run `jobguard help` for usage.")
      2
    rescue Error => e
      @err.puts("jobguard: #{Redactor.scrub(e.message, limit: 2000)}")
      2
    rescue StandardError, ScriptError => e
      @err.puts("jobguard: #{e.class}: #{Redactor.scrub(e.message, limit: 2000)}", *e.backtrace.to_a.first(1).map { |line| "  at #{line}" })
      2
    rescue Interrupt
      @err.puts("jobguard: interrupted; owned workers were stopped")
      2
    end

    def command_doctor
      load_project
      preflight = Infrastructure::Preflight.new(config: JobGuard.configuration, adapter: adapter)
      checks = preflight.report
      emit(
        JSON.pretty_generate("ok" => checks.all?(&:ok?), "adapter" => adapter.name, "checks" => checks.map(&:to_h)),
        (["JobGuard #{VERSION} doctor | #{adapter.name}"] + checks.map do |check|
          "  #{check.ok? ? "ok  " : "FAIL"} #{check.name}: #{check.to_h["message"]}"
        end).join("\n")
      )
      checks.all?(&:ok?) ? 0 : 2
    end

    def command_claim
      load_project
      Infrastructure::Preflight.verify_opt_in!
      adapter.verify_installed!
      preflight = Infrastructure::Preflight.new(config: JobGuard.configuration, adapter: adapter)
      preflight.verify_hosts!
      @out.puts("Owner: #{preflight.owner}", *preflight.resources.map { |resource| "  #{resource.description}" })
      unless confirmed?("Claim these services as disposable? Everything in them may be deleted at any time.")
        @err.puts("jobguard: nothing was claimed; answer y in a terminal or pass --yes")
        return 2
      end

      preflight.resources.each do |resource|
        outcome = Infrastructure::Ownership.claim!(resource, preflight.owner)
        @out.puts("#{resource.description}: #{outcome.to_s.tr("_", " ")}")
      end
      0
    end

    def command_capabilities
      load_project
      capabilities = adapter.capabilities
      emit(JSON.pretty_generate(capabilities.to_h), capabilities_text(capabilities))
      0
    end

    def command_run
      results = run_scenarios
      report = Reporters.render(@options[:format], results)
      if @options[:output]
        Infrastructure::AtomicFile.write(output_path, report)
        @out.puts("Report written to #{@options[:output]}")
      else
        @out.write(report)
      end
      Status.exit_code_for(results)
    rescue SystemCallError => e
      raise ReportError, "the report could not be written: #{e.class}"
    end

    def command_compare
      raise UsageError, "compare needs --adapters NAME,NAME" unless @options[:adapters]
      raise UsageError, "compare writes text or json" unless %w[text json].include?(@options[:format])

      require_files!
      require "jobguard/comparison"
      comparison = Comparison.new(
        adapters: @options[:adapters], arguments: forwarded_arguments, chdir: Dir.pwd, timeout: @options[:timeout] || 600,
        command: [RbConfig.ruby, File.expand_path("../../exe/jobguard", __dir__)]
      ).call
      report = comparison.render(@options[:format])
      @options[:output] ? Infrastructure::AtomicFile.write(output_path, report) : @out.write(report)
      comparison.exit_code
    end

    def command_cleanup
      load_project
      Infrastructure::Preflight.verify_opt_in!
      preflight = Infrastructure::Preflight.new(config: JobGuard.configuration, adapter: adapter)
      adapter.verify_installed!
      preflight.verify_hosts!
      preflight.verify_ownership!
      require "jobguard/cleanup"
      outcomes = Cleanup.new(JobGuard.configuration).call
      @out.puts("Nothing to clean up") if outcomes.empty?
      outcomes.each { |outcome| @out.puts("#{outcome.run_id}: #{outcome.action} (#{outcome.detail})") }
      outcomes.any? { |outcome| outcome.action == :failed } ? 2 : 0
    end

    def command_init
      directory = File.directory?(File.join(@options[:app], "spec")) ? "spec" : "test"
      relative = File.join(directory, "jobguard", "config.rb")
      path = File.join(@options[:app], relative)
      raise ConfigurationError, "#{relative} already exists and was left unchanged" if File.exist?(path)

      @out.puts("This creates #{relative}:", "", CONFIG_TEMPLATE, "")
      unless confirmed?("Create this file?")
        @err.puts("jobguard: nothing was created; answer y in a terminal or pass --yes")
        return 2
      end

      Infrastructure::AtomicFile.write(path, CONFIG_TEMPLATE)
      @out.puts("Created #{relative}")
      0
    end

    private

    def help_requested?(command, argv)
      catch(:help) do
        parser(command).parse!(argv)
        return false
      end
      true
    end

    def parser(command)
      OptionParser.new do |options|
        options.banner = "Usage: jobguard #{command} [options]\n#{COMMANDS.fetch(command)}"
        options.on("--app PATH", "Application root (default: current directory)") { |value| @options[:app] = File.expand_path(value) }
        add_project_options(options, command) unless command == "init"
        add_run_options(options, command) if %w[run compare].include?(command)
        if formats(command)
          options.on("--format FORMAT", formats(command), "Output format: #{formats(command).join(", ")}") do |value|
            @options[:format] = value
          end
        end
        options.on("--yes", "Answer yes to the confirmation") { @options[:yes] = true } if %w[claim init].include?(command)
        options.on("-h", "--help", "Show this help") do
          @out.puts(options)
          throw(:help)
        end
      end
    end

    def formats(command)
      { "run" => %w[text json junit html], "compare" => %w[text json], "doctor" => %w[text json], "capabilities" => %w[text json] }[command]
    end

    def add_project_options(options, command)
      options.on("--config PATH", "JobGuard configuration file") { |value| @options[:config] = value }
      if command == "compare"
        options.on("--adapters LIST", Array, "Comma separated adapters") { |value| @options[:adapters] = value }
      else
        options.on("--adapter NAME", "Queue adapter to use") { |value| @options[:adapter] = value }
      end
    end

    def add_run_options(options, command)
      options.on("--file PATH", "Scenario file, can be repeated") { |value| @options[:files] << value }
      options.on("--only TEXT", "Only run scenarios whose name contains TEXT") { |value| @options[:only] = value }
      options.on("--diagnostics", "Keep run files and show redacted worker log excerpts") { @options[:diagnostics] = true } if command == "run"
      options.on("--output PATH", "Write the report to a file") { |value| @options[:output] = value }
      options.on("--timeout SECONDS", Float, "Time limit for each adapter") { |value| @options[:timeout] = value } if command == "compare"
    end

    def load_project
      ENV["RAILS_ENV"] = "test" if ENV["RAILS_ENV"].to_s.empty? && ENV["RACK_ENV"].to_s.empty?
      Infrastructure::Preflight.verify_environment!
      ENV["JOBGUARD_ADAPTER"] = @options[:adapter] if @options[:adapter]
      environment = File.join(@options[:app], "config", "environment.rb")
      require environment if File.file?(environment)
      load_configuration
      Infrastructure::Preflight.verify_environment!
    end

    def load_configuration
      path = @options[:config] || DEFAULT_CONFIGS.find { |candidate| File.file?(File.join(@options[:app], candidate)) }
      if path
        full = File.expand_path(path, @options[:app])
        raise ConfigurationError, "configuration file #{path} does not exist" unless File.file?(full)

        load(full)
      end
      JobGuard.adapter_override = @options[:adapter]&.to_sym
      JobGuard.enable_diagnostics if @options[:diagnostics]
    end

    def adapter
      @adapter ||= begin
        name = @options[:adapter] || JobGuard.configuration.adapter
        raise UsageError, "no adapter selected; pass --adapter or set config.adapter" unless name

        Adapters.fetch(name)
      end
    end

    def run_scenarios
      require_files!
      load_project
      @options[:files].each { |file| load(scenario_path(file)) }
      selected = JobGuard.definitions.select { |definition| @options[:only].nil? || definition.name.include?(@options[:only]) }
      raise UsageError, "no scenario matched; define them with JobGuard.define(\"name\") { ... }" if selected.empty?

      selected.map { |definition| run_definition(definition) }
    end

    def run_definition(definition)
      built = definition.block.call
      case built
      when ScenarioBuilder then built.named(definition.name).run
      when Result then built
      else raise DefinitionError, "scenario #{definition.name.inspect} must return JobGuard.scenario(...), got #{built.class}"
      end
    end

    def require_files!
      raise UsageError, "pass at least one scenario file with --file" if @options[:files].empty?

      @options[:files].each { |file| scenario_path(file) }
    end

    def scenario_path(file)
      raise UsageError, "scenario files must be local paths" if file.match?(%r{\A[a-z][a-z0-9+.-]*://}i)

      path = File.expand_path(file)
      raise UsageError, "scenario file #{file} does not exist" unless File.file?(path)

      path
    end

    def output_path
      path = File.expand_path(@options[:output])
      raise UsageError, "--output points at a directory" if File.directory?(path)

      path
    end

    def forwarded_arguments
      arguments = @options[:files].flat_map { |file| ["--file", scenario_path(file)] }
      arguments.push("--app", @options[:app])
      arguments.push("--config", @options[:config]) if @options[:config]
      arguments.push("--only", @options[:only]) if @options[:only]
      arguments
    end

    def confirmed?(question)
      return true if @options[:yes]
      return false unless @input.respond_to?(:tty?) && @input.tty?

      @out.print("#{question} [y/N] ")
      @input.gets.to_s.strip.casecmp?("y")
    end

    def emit(json, text)
      @out.puts(@options[:format] == "json" ? json : text)
    end

    def capabilities_text(capabilities)
      title = [capabilities.adapter, capabilities.version, capabilities.edition].compact.join(" ")
      lines = ["#{title} (#{capabilities.tested_version? ? "tested version" : "not a tested version"})"]
      capabilities.entries.each do |entry|
        lines << "  #{entry.supported? ? "yes" : "no "} #{entry.scenario}#{" — #{entry.note}" if entry.note}"
      end
      lines.join("\n")
    end

    def version
      @out.puts(VERSION)
      0
    end

    def usage(code)
      @out.puts("Usage: jobguard COMMAND [options]", "")
      COMMANDS.each { |name, summary| @out.puts("  #{name.ljust(14)}#{summary}") }
      @out.puts("", "Exit codes: 0 passed, 1 an invariant failed, 2 invalid, unsupported or broken setup, 3 inconclusive")
      code
    end
  end
end
