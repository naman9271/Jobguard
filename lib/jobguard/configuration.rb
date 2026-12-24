module JobGuard
  class Configuration
    DEFAULTS = {
      environment: "test",
      adapter: nil,
      execution_mode: :real_worker,
      timeout_seconds: 30,
      boot_timeout_seconds: 30,
      shutdown_timeout_seconds: 2,
      teardown_timeout_seconds: 15,
      poll_interval_seconds: 0.05,
      settle_seconds: 0.5,
      recovery_window_seconds: 4,
      negative_window_seconds: 2,
      transaction_hold_seconds: 1,
      artifacts_dir: "tmp/jobguard",
      write_reports: true,
      allow_destructive_faults: false,
      allowed_hosts: ["127.0.0.1", "localhost", "::1"].freeze,
      require_owned_resources: true,
      owner: nil,
      app_root: nil,
      worker_env: {}.freeze,
      diagnostics: false,
      redact: [].freeze,
      seed: nil
    }.freeze

    EXECUTION_MODES = %i[real_worker direct_replay].freeze
    DURATIONS = %i[
      timeout_seconds boot_timeout_seconds shutdown_timeout_seconds teardown_timeout_seconds
      poll_interval_seconds settle_seconds recovery_window_seconds negative_window_seconds
      transaction_hold_seconds
    ].freeze
    MAX_DURATION = 3600
    BOOLEANS = %i[allow_destructive_faults diagnostics write_reports].freeze
    OWNER_FORMAT = /\A[a-zA-Z0-9][a-zA-Z0-9_.-]{0,62}\z/
    ENV_NAME_FORMAT = /\A[A-Za-z_][A-Za-z0-9_]*\z/
    RESERVED_ENV = /\A(JOBGUARD_|RAILS_ENV\z|RACK_ENV\z|BUNDLE_|RUBYOPT\z|RUBYLIB\z|LD_)/

    attr_accessor(*DEFAULTS.keys)

    def self.build
      new.tap { |config| yield config if block_given? }.finalize!
    end

    def initialize(**overrides)
      DEFAULTS.merge(overrides).each { |key, value| public_send(:"#{key}=", value) }
    end

    def with(**overrides)
      self.class.new(**to_options, **overrides).finalize!
    end

    def finalize!
      normalize
      validate!
      freeze
    end

    def app_path
      app_root || Dir.pwd
    end

    def artifacts_path
      File.expand_path(artifacts_dir, app_path)
    end

    def to_h
      {
        "environment" => environment,
        "adapter" => adapter&.to_s,
        "execution_mode" => execution_mode.to_s,
        "artifacts_dir" => artifacts_dir.to_s,
        "allow_destructive_faults" => allow_destructive_faults,
        "allowed_hosts" => allowed_hosts,
        "require_owned_resources" => require_owned_resources,
        "worker_env" => worker_env.keys.sort,
        "redact" => redact.size,
        "seed" => seed
      }.merge(DURATIONS.to_h { |key| [key.to_s, public_send(key)] })
    end

    def inspect
      "#<JobGuard::Configuration #{Redactor.scrub(to_h.inspect, limit: 2000)}>"
    end

    private

    def to_options
      DEFAULTS.keys.to_h { |key| [key, public_send(key)] }
    end

    def normalize
      self.environment = environment.to_s.dup.freeze
      self.adapter = adapter.to_s.to_sym if adapter
      self.execution_mode = execution_mode.to_s.to_sym
      self.allowed_hosts = Array(allowed_hosts).map { |host| host.to_s.strip.downcase.freeze }.freeze
      self.worker_env = worker_env.to_h { |key, value| [key.to_s.freeze, value.nil? ? nil : value.to_s.freeze] }.freeze
      self.app_root = File.expand_path(app_root.to_s).freeze if app_root
      self.artifacts_dir = artifacts_dir.to_s.dup.freeze
      self.owner = owner.to_s.dup.freeze if owner
      self.redact = Array(redact).dup.freeze
      self.seed ||= Random.new_seed % (2**31)
    end

    def validate!
      problems = environment_problems + duration_problems + boolean_problems + safety_problems + redaction_problems + path_problems + worker_env_problems
      return if problems.empty?

      raise ConfigurationError, "Invalid JobGuard configuration: #{problems.join("; ")}"
    end

    def environment_problems
      problems = []
      problems << "environment must be \"test\" (JobGuard never runs anywhere else)" unless environment == "test"
      problems << "execution_mode must be one of #{EXECUTION_MODES.join(", ")}" unless EXECUTION_MODES.include?(execution_mode)
      problems << "seed must be an Integer" unless seed.is_a?(Integer)
      problems
    end

    def duration_problems
      DURATIONS.filter_map do |key|
        value = public_send(key)
        next if value.is_a?(Numeric) && value.real? && value.to_f.finite? && value.positive? && value <= MAX_DURATION

        "#{key} must be a number between 0 and #{MAX_DURATION}"
      end
    end

    def boolean_problems
      BOOLEANS.filter_map { |key| "#{key} must be true or false" unless [true, false].include?(public_send(key)) }
    end

    def safety_problems
      problems = []
      unless require_owned_resources == true
        problems << "require_owned_resources cannot be turned off; claim a disposable environment with `jobguard claim` instead"
      end
      problems << "allowed_hosts must list at least one host" if allowed_hosts.empty? || allowed_hosts.any?(&:empty?)
      problems << "allowed_hosts must be exact host names, wildcards are not accepted" if allowed_hosts.any? { |host| host.match?(/[*?\s]/) }
      problems << "owner must match #{OWNER_FORMAT.source}" if owner && !owner.match?(OWNER_FORMAT)
      problems
    end

    def redaction_problems
      return [] if redact.all? { |pattern| pattern.is_a?(Regexp) || (pattern.is_a?(String) && !pattern.empty?) }

      ["redact must list Regexps or non-empty Strings"]
    end

    def path_problems
      return ["artifacts_dir must not be empty"] if artifacts_dir.strip.empty?
      return ["artifacts_dir must not contain null bytes"] if artifacts_dir.include?("\0")

      forbidden = ["/", Dir.home, app_path, "/tmp", "/etc", "/usr", "/var"].map { |path| File.expand_path(path) }
      problems = []
      problems << "artifacts_dir must be a dedicated directory" if forbidden.include?(artifacts_path)
      problems << "artifacts_dir points at an existing file" if File.file?(artifacts_path)
      problems
    end

    def worker_env_problems
      worker_env.keys.filter_map do |name|
        if !name.match?(ENV_NAME_FORMAT)
          "worker_env contains an invalid variable name"
        elsif name.match?(RESERVED_ENV)
          "worker_env must not override #{name}"
        end
      end
    end
  end
end
