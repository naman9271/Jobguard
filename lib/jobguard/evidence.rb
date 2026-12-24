module JobGuard
  class Evidence
    Requirement = Data.define(:name, :satisfied, :detail) do
      def to_h
        { "name" => name, "satisfied" => satisfied, "detail" => detail && Redactor.scrub(detail) }
      end
    end

    attr_reader :requirements, :violations, :facts

    def initialize
      @requirements = []
      @violations = []
      @facts = {}
    end

    def require(name, satisfied, detail = nil)
      @requirements << Requirement.new(name: name, satisfied: satisfied ? true : false, detail: detail)
      satisfied ? true : false
    end

    def violate(message)
      @violations << message
    end

    def record(key, value)
      @facts[key.to_s] = value
    end

    def missing
      requirements.reject(&:satisfied)
    end

    def complete?
      missing.empty?
    end
  end
end
