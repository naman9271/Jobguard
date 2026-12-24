module JobGuard
  Capability = Data.define(:scenario, :supported, :note) do
    def supported?
      supported
    end

    def to_h
      { "scenario" => scenario.to_s, "supported" => supported, "note" => note }
    end
  end

  class Capabilities
    attr_reader :adapter, :version, :edition, :tested_versions, :features

    def initialize(adapter:, version:, edition: nil, tested_versions: [], features: {})
      @adapter = adapter
      @version = version
      @edition = edition
      @tested_versions = tested_versions.freeze
      @features = features.freeze
      @entries = {}
      yield self if block_given?
      @entries.freeze
    end

    def support(*scenarios, note: nil)
      scenarios.each { |scenario| @entries[scenario] = Capability.new(scenario: scenario, supported: true, note: note) }
    end

    def reject(*scenarios, note:)
      scenarios.each { |scenario| @entries[scenario] = Capability.new(scenario: scenario, supported: false, note: note) }
    end

    def [](scenario)
      @entries[scenario] || Capability.new(scenario: scenario, supported: false, note: "not declared by the #{adapter} adapter")
    end

    def supports?(scenario)
      self[scenario].supported?
    end

    def feature?(name)
      features.fetch(name, false) == true
    end

    def tested_version?
      tested_versions.include?(version)
    end

    def entries
      Scenarios.ids.map { |id| self[id] }
    end

    def to_text
      lines = ["#{[adapter, version, edition].compact.join(" ")} (#{tested_version? ? "tested version" : "not a tested version"})"]
      entries.each { |entry| lines << "  #{entry.supported? ? "yes" : "no "} #{entry.scenario}#{" — #{entry.note}" if entry.note}" }
      lines.join("\n")
    end

    def to_h
      {
        "adapter" => adapter.to_s,
        "version" => version,
        "edition" => edition,
        "tested_version" => tested_version?,
        "tested_versions" => tested_versions,
        "features" => features.transform_keys(&:to_s),
        "scenarios" => entries.map(&:to_h)
      }
    end
  end
end
