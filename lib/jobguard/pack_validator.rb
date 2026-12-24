module JobGuard
  class PackValidator
    def initialize(pack, document)
      @pack = pack
      @document = document
    end

    def problems
      found = header_problems + parameter_problems + requirement_problems
      return found + ["scenarios must be a list with 1 to #{Pack::MAX_SCENARIOS} entries"] unless scenario_count?

      found + @pack.scenarios.each_with_index.flat_map { |item, index| scenario_problems(item, index) } + repeated_ids
    end

    private

    def scenario_count?
      @document["scenarios"].is_a?(Array) && @document["scenarios"].size.between?(1, Pack::MAX_SCENARIOS)
    end

    def header_problems
      unknown = @document.keys - Pack::KEYS
      found = []
      found << "unknown keys: #{unknown.join(", ")}" if unknown.any?
      found << "name must match #{Pack::NAME.source}" unless @pack.name.match?(Pack::NAME)
      found << "version must be 1" unless @document["version"] == 1
      found << "backends must name at least one of #{known_backends.join(", ")}" unless @pack.backends.any? && (@pack.backends - known_backends).empty?
      found + limit_problems
    end

    def known_backends
      Adapters.names.map(&:to_s) - ["direct"]
    end

    def limit_problems
      limits = @document["limits"]
      return [] if limits.nil?
      return ["limits only knows timeout_seconds"] unless limits.is_a?(Hash) && (limits.keys - ["timeout_seconds"]).empty?

      seconds = limits["timeout_seconds"]
      seconds.is_a?(Numeric) && seconds.positive? && seconds <= Configuration::MAX_DURATION ? [] : ["timeout_seconds is out of range"]
    end

    def requirement_problems
      requires = @document["requires"]
      return [] if requires.nil?
      return ["requires must be a mapping with jobguard"] unless requires.is_a?(Hash) && requires.keys == ["jobguard"]

      current = Gem::Version.new(VERSION)
      return [] if [current, current.release].any? { |version| Gem::Requirement.new(requires["jobguard"].to_s).satisfied_by?(version) }

      ["it needs jobguard #{requires["jobguard"]}, this is #{VERSION}"]
    rescue Gem::Requirement::BadRequirementError
      ["requires.jobguard is not a version requirement"]
    end

    def parameter_problems
      return ["parameters must be a mapping"] unless @document["parameters"].nil? || @document["parameters"].is_a?(Hash)

      @pack.parameters.flat_map do |name, details|
        next ["parameter #{name} must be a mapping"] unless details.is_a?(Hash)

        type = Pack::PARAMETER_TYPES[details["type"]]
        next ["parameter #{name} has the unknown type #{details["type"].inspect}"] unless type
        next [] if details["default"].nil? || type.call(details["default"])

        ["the default of #{name} is not a valid #{details["type"]}"]
      end
    end

    def scenario_problems(item, index)
      return ["scenario #{index + 1} must be a mapping"] unless item.is_a?(Hash)

      label = "scenario #{item["id"] || (index + 1)}"
      checks = %i[identity_problems kind_problems fault_problems after_problems dependency_problems reference_problems]
      checks.flat_map { |check| send(check, item) }.map { |text| "#{label}: #{text}" }
    end

    def identity_problems(item)
      unknown = item.keys - Pack::SCENARIO_KEYS
      found = []
      found << "unknown keys: #{unknown.join(", ")}" if unknown.any?
      found << "id must match #{Pack::NAME.source}" unless item["id"].to_s.match?(Pack::NAME)
      found
    end

    def kind_problems(item)
      scenario = Scenarios.all[item["scenario"].to_s.to_sym]
      return ["unknown scenario #{item["scenario"].inspect}"] unless scenario

      kind = item["idempotent"]
      kind.nil? || Idempotency::KINDS.key?(kind.to_s.to_sym) ? [] : ["unknown kind of effect #{kind.inspect}"]
    end

    def fault_problems(item)
      scenario = Scenarios.all[item["scenario"].to_s.to_sym]
      fault = item["fault"]
      return [] if scenario.nil?
      return scenario.fault_required? ? ["#{scenario.id} needs a fault"] : [] if fault.nil?
      return ["fault must be a mapping"] unless fault.is_a?(Hash)

      found = []
      unknown = fault.keys - Pack::FAULT_KEYS
      found << "unknown fault keys: #{unknown.join(", ")}" if unknown.any?
      found << "#{scenario.id} does not take #{fault["type"].inspect}" unless scenario.fault_types.map(&:to_s).include?(fault["type"])
      found << "the fault has no valid checkpoint" unless checkpoint?(fault["checkpoint"])
      found
    end

    def after_problems(item)
      point = item["after"]
      return [] if point.nil? || checkpoint?(point)

      ["after must name a checkpoint"]
    end

    def checkpoint?(value)
      reference?(value) || value.to_s.match?(Faults::Plan::CHECKPOINT_FORMAT)
    end

    def dependency_problems(item)
      dependency = item["dependency"]
      return [] if dependency.nil?
      return ["dependency needs env and plan"] unless dependency.is_a?(Hash) && dependency.keys.sort == %w[env plan] && dependency["plan"].is_a?(Array)

      Infrastructure::HttpFixture.validate_plan!(dependency["plan"].map { |step| step.is_a?(String) ? step.to_sym : step })
      []
    rescue DefinitionError => e
      [e.message]
    end

    def reference_problems(item)
      missing = references(item) - @pack.parameters.keys
      missing.map { |name| "it uses the undeclared parameter #{name}" }
    end

    def references(value)
      case value
      when Hash then value.values.flat_map { |entry| references(entry) }
      when Array then value.flat_map { |entry| references(entry) }
      when Pack::REFERENCE then [value[Pack::REFERENCE, 1]]
      else []
      end
    end

    def reference?(value)
      value.is_a?(String) && value.match?(Pack::REFERENCE)
    end

    def repeated_ids
      ids = @pack.scenarios.filter_map { |item| item["id"] if item.is_a?(Hash) }
      ids.tally.select { |_, count| count > 1 }.keys.map { |id| "the id #{id} is used more than once" }
    end
  end
end
