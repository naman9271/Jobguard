module JobGuard
  class Project
    DEFAULT_CONFIGS = %w[spec/jobguard/config.rb test/jobguard/config.rb].freeze
    PACK_BINDINGS = %w[spec/jobguard/packs test/jobguard/packs].freeze

    class Missing < ConfigurationError; end

    attr_reader :app

    def initialize(app:, config: nil, adapter: nil, diagnostics: false)
      @app = app
      @config = config
      @adapter_name = adapter
      @diagnostics = diagnostics
    end

    def load!
      return self if @loaded

      ENV["RAILS_ENV"] = "test" if ENV["RAILS_ENV"].to_s.empty? && ENV["RACK_ENV"].to_s.empty?
      Infrastructure::Preflight.verify_environment!
      ENV["JOBGUARD_ADAPTER"] = @adapter_name if @adapter_name
      environment = File.join(app, "config", "environment.rb")
      require environment if File.file?(environment)
      load_configuration
      Infrastructure::Preflight.verify_environment!
      @loaded = true
      self
    end

    def adapter
      @adapter ||= begin
        name = @adapter_name || JobGuard.configuration.adapter
        raise Missing, "no adapter selected; pass --adapter or set config.adapter" unless name

        Adapters.fetch(name)
      end
    end

    def self.scenario_path(file)
      raise Missing, "scenario files must be local paths" if file.match?(%r{\A[a-z][a-z0-9+.-]*://}i)

      path = File.expand_path(file)
      raise Missing, "scenario file #{file} does not exist" unless File.file?(path)

      path
    end

    def define(files)
      paths = files.map { |file| self.class.scenario_path(file) }
      load!
      paths.each { |path| load(path) }
      self
    end

    def pack_binding(name)
      raise Missing, "#{name.inspect} is not a pack name" unless name.match?(Pack::NAME)

      relative = PACK_BINDINGS.map { |directory| File.join(directory, "#{name}.rb") }
      relative.map { |path| File.join(app, path) }.find { |path| File.file?(path) } ||
        raise(Missing, "the pack #{name} needs a file that names your job, such as #{relative.first}; see docs/scenario-packs.md")
    end

    def definitions(only: nil, pack: nil)
      selected = JobGuard.definitions
      selected = selected.select { |definition| definition.pack == pack } if pack
      selected = selected.select { |definition| definition.name.include?(only) } if only
      raise Missing, "no scenario matched; define them with JobGuard.define(\"name\") { ... }" if selected.empty?

      selected
    end

    def run(definitions)
      definitions.map do |definition|
        definition.run
      rescue *FATAL
        raise
      rescue Exception => e
        yield e if block_given?
        Result.broken(name: definition.name, adapter: adapter.name, config: JobGuard.configuration, error: e)
      end
    end

    def preflight
      Infrastructure::Preflight.new(config: JobGuard.configuration, adapter: adapter)
    end

    private

    def load_configuration
      path = @config || DEFAULT_CONFIGS.find { |candidate| File.file?(File.join(app, candidate)) }
      if path
        full = File.expand_path(path, app)
        raise ConfigurationError, "configuration file #{path} does not exist" unless File.file?(full)

        load(full)
      end
      JobGuard.adapter_override = @adapter_name&.to_sym
      JobGuard.enable_diagnostics if @diagnostics
    end
  end
end
