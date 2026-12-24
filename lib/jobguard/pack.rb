require "yaml"

module JobGuard
  class Pack
    BUILT_IN = File.expand_path("packs", __dir__)
    LOCAL = %w[spec/jobguard/packs test/jobguard/packs].freeze
    MAX_BYTES = 256 * 1024
    MAX_SCENARIOS = 50
    NAME = /\A[a-z][a-z0-9_-]{0,63}\z/
    REFERENCE = /\A\$\{([a-z][a-z0-9_]*)\}\z/
    KEYS = %w[name version summary requires backends parameters limits scenarios].freeze
    PARAMETER_TYPES = {
      "checkpoint" => ->(value) { value.to_s.match?(Faults::Plan::CHECKPOINT_FORMAT) }, "integer" => ->(value) { value.is_a?(Integer) },
      "number" => ->(value) { value.is_a?(Numeric) }, "variable" => ->(value) { value.to_s.match?(Configuration::ENV_NAME_FORMAT) }
    }.freeze
    SCENARIO_KEYS = %w[id title scenario idempotent after times fault deliveries dependency attempts outcome recovery timeout].freeze
    FAULT_KEYS = %w[type checkpoint times seconds attempt].freeze
    DESTRUCTIVE = %w[terminate_worker kill_worker].freeze

    class << self
      def read(path)
        raise DefinitionError, "#{File.basename(path)} is larger than #{MAX_BYTES / 1024} KB" if File.size(path) > MAX_BYTES

        document = YAML.safe_load(File.read(path, encoding: Encoding::UTF_8), aliases: false)
        new(document, path: path)
      rescue Psych::Exception, EncodingError => e
        raise DefinitionError, "#{File.basename(path)} is not a plain YAML document (#{e.class})"
      end

      def files(directory)
        Dir[File.join(directory, "*.{yml,yaml}")]
      end

      def all(app_path)
        ([BUILT_IN] + LOCAL.map { |path| File.join(app_path, path) }).flat_map { |directory| files(directory) }.map { |path| read(path) }
      end

      def find(name, app_path)
        found = all(app_path).select { |pack| pack.name == name }
        raise DefinitionError, "there is no pack named #{name.inspect}; see jobguard scenarios list" if found.empty?
        raise DefinitionError, "the pack #{name.inspect} exists more than once: #{found.map(&:path).join(", ")}" if found.size > 1

        found.first.tap(&:validate!)
      end
    end

    attr_reader :path

    def initialize(document, path: nil)
      raise DefinitionError, "a pack is a YAML mapping" unless document.is_a?(Hash)

      @document = document
      @path = path
    end

    def name
      Redactor.single_line(@document["name"])
    end

    def summary
      Redactor.single_line(@document["summary"])
    end

    def backends
      list(@document["backends"])
    end

    def scenarios
      list(@document["scenarios"])
    end

    def parameters
      @document["parameters"].is_a?(Hash) ? @document["parameters"] : {}
    end

    def built_in?
      path.to_s.start_with?("#{BUILT_IN}/")
    end

    def destructive?
      scenarios.any? { |item| item.is_a?(Hash) && item["fault"].is_a?(Hash) && DESTRUCTIVE.include?(item.dig("fault", "type")) }
    end

    def validate!
      return if problems.empty?

      raise DefinitionError, "the pack #{name.inspect} is not valid: #{problems.join("; ")}"
    end

    def problems
      @problems ||= PackValidator.new(self, @document).problems
    end

    def names
      scenarios.map { |item| scenario_name(item) }
    end

    def scenario_name(item)
      return "#{name}: not a mapping" unless item.is_a?(Hash)

      "#{name}: #{Redactor.single_line(item["title"] || item["id"].to_s.tr("_-", "  "))}"
    end

    def build(item, subject)
      values = settings(subject)
      resolved = resolve(item, values)
      builder = JobGuard.scenario(resolved.fetch("scenario").to_sym)
      subject.after(resolved["after"]) if resolved["after"]
      subject.apply(
        builder, idempotent: resolved["idempotent"], times: resolved.fetch("times", 1), completes: [nil, "completed"].include?(resolved["outcome"]),
                 dependency: resolved.key?("dependency")
      )
      apply(builder, resolved)
      builder.timeout([resolved["timeout"], @document.dig("limits", "timeout_seconds")].compact.min) if resolved["timeout"] || @document.dig("limits",
                                                                                                                                             "timeout_seconds")
      builder
    end

    private

    def apply(builder, item)
      apply_fault(builder, item["fault"]) if item["fault"]
      builder.deliveries(item["deliveries"].fetch("count"), concurrent: item["deliveries"].fetch("concurrent", false)) if item["deliveries"]
      if item["dependency"]
        plan = item["dependency"].fetch("plan").map { |step| step.is_a?(Integer) ? step : step.to_sym }
        builder.dependency(env: item["dependency"].fetch("env"), plan: plan)
      end
      builder.expect_attempts(item["attempts"]) if item["attempts"]
      builder.expect_outcome(item["outcome"].to_sym) if item["outcome"]
      builder.recovery(item["recovery"].to_sym) if item["recovery"]
    end

    def apply_fault(builder, fault)
      options = fault.slice("times", "seconds", "attempt").transform_keys(&:to_sym)
      builder.fault(fault.fetch("type").to_sym, checkpoint: fault.fetch("checkpoint"), **options)
    end

    def settings(subject)
      unknown = subject.settings.keys - parameters.keys
      raise DefinitionError, "the pack #{name} has no parameter #{unknown.join(", ")}; it has #{parameters.keys.join(", ")}" if unknown.any?

      parameters.to_h do |key, details|
        value = subject.settings.fetch(key, details["default"])
        raise DefinitionError, "the pack #{name} needs .set(#{key}: ...): #{details["summary"]}" if value.nil?
        raise DefinitionError, "#{key} is not a valid #{details["type"]}" unless PARAMETER_TYPES.fetch(details["type"]).call(value)

        [key, value]
      end
    end

    def resolve(value, settings)
      case value
      when Hash then value.transform_values { |item| resolve(item, settings) }
      when Array then value.map { |item| resolve(item, settings) }
      when REFERENCE then settings.fetch(value[REFERENCE, 1])
      else value
      end
    end

    def list(value)
      value.is_a?(Array) ? value : []
    end
  end
end
