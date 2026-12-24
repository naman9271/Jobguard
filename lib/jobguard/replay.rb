require "json"

module JobGuard
  class Replay
    FORMAT = "jobguard-replay".freeze
    TRUSTED_SOURCE = %r{\A(spec|test)/jobguard/(packs/)?[\w-]+\.rb\z}
    EXIT_CODES = {
      "reproduced" => 1, "different_failure" => 1, "blocked" => 2, "inconclusive" => 3, "changed_definition" => 3, "not_reproduced" => 0
    }.freeze
    MAX_TIMES = 20

    def self.export(result)
      raise ReportError, "#{result.name} passed, so there is no failure to replay" if result.success?

      generated = result.name[Chaos::CASE_NAME, 1]
      raise ReportError, "#{result.name} is a generated case; run it again with jobguard chaos --case #{generated}" if generated

      Envelope.seal(FORMAT, { "result" => result.to_h })
    end

    attr_reader :recorded, :runs

    def self.read(path)
      envelope = Envelope.open(path, FORMAT)
      raise ReportError, "#{path} was changed or damaged after it was written" unless envelope.intact?

      new(ReportFile.new(envelope.payload["result"], label: File.basename(path)).results.first)
    end

    def initialize(recorded)
      @recorded = recorded
      @runs = []
    end

    def adapter
      recorded.adapter["name"]
    end

    def source(app_path)
      fingerprint = recorded.fingerprint || {}
      relative = fingerprint["source_path"].to_s
      raise ConfigurationError, "the bundle does not name a scenario file; pass it with --file" unless relative.match?(TRUSTED_SOURCE)

      path = File.join(app_path, relative)
      raise ConfigurationError, "#{relative} does not exist here; pass the scenario file with --file" unless File.file?(path) && !File.symlink?(path)
      return path if Digest::SHA256.file(path).hexdigest == fingerprint["source_digest"]

      raise ConfigurationError, "#{relative} has changed since the failure was recorded; pass it with --file to run the current version"
    end

    def settings
      recorded.configuration.slice(*Configuration::DURATIONS.map(&:to_s)).transform_keys(&:to_sym)
              .select { |_, value| value.is_a?(Numeric) && value.positive? && value <= Configuration::MAX_DURATION }
              .merge(recorded.seed.is_a?(Integer) ? { seed: recorded.seed } : {})
    end

    def run(definitions, times: 1)
      definition = definitions.find { |item| [item.name, Redactor.scrub(item.name)].include?(recorded.name) }
      raise ConfigurationError, "the scenario #{recorded.name.inspect} is not defined in the loaded files" unless definition

      times.times do
        @runs << yield(definition)
        break if %w[reproduced different_failure].include?(classify(@runs.last))
      end
      self
    end

    def outcome
      found = runs.map { |result| classify(result) }
      worst = EXIT_CODES.keys.find { |name| found.include?(name) } || "blocked"
      worst == "not_reproduced" && other_checks? ? "changed_definition" : worst
    end

    def exit_code
      EXIT_CODES.fetch(outcome)
    end

    def differences
      current = runs.last
      found = %w[definition configuration environment source_digest].reject { |key| fingerprint(recorded, key) == fingerprint(current, key) }
      found << "seed" if recorded.seed != current.seed
      found
    end

    def precision
      differences.empty? ? "same configuration" : "approximate"
    end

    def to_h
      {
        "schema_version" => 1, "format" => "jobguard-replay-result", "scenario" => recorded.name, "outcome" => outcome, "precision" => precision,
        "differences" => differences, "recorded" => summary(recorded), "runs" => runs.map { |result| summary(result).merge("outcome" => classify(result)) },
        "exit_code" => exit_code, "note" => note
      }
    end

    def to_text
      lines = ["Replay of #{recorded.name} [#{adapter}], recorded as #{recorded.status.to_s.tr("_", " ")}"]
      recorded.reasons.first(5).each { |reason| lines << "  recorded: #{reason}" }
      runs.each_with_index do |result, index|
        lines << "  run #{index + 1}: #{classify(result).tr("_", " ")} (#{result.status.to_s.tr("_", " ")})"
        result.reasons.first(5).each { |reason| lines << "    #{reason}" }
      end
      lines << "  precision: #{precision}#{" (different: #{differences.join(", ").tr("_", " ")})" if differences.any?}"
      lines.push("#{outcome.tr("_", " ").capitalize}.", note)
      "#{Redactor.scrub(lines.join("\n"), limit: 1_000_000)}\n"
    end

    private

    def note
      "The replay uses the recorded settings, faults and seed. The operating system still decides when processes and threads run."
    end

    def summary(result)
      { "run_id" => result.run_id, "adapter" => result.adapter["name"], "status" => result.status.to_s, "reasons" => result.reasons.map do |text|
        Redactor.scrub(text)
      end }
    end

    def other_checks?
      runs.any? { |result| result.definition && recorded.definition && checks(result) != checks(recorded) }
    end

    def checks(result)
      JSON.parse(JSON.generate(Redactor.deep(result.definition.except("job"))))
    end

    def fingerprint(result, key)
      result.fingerprint&.fetch(key, nil)
    end

    def classify(result)
      return "blocked" if result.unsupported? || result.infrastructure_error?
      return "not_reproduced" if result.success?
      return unproven(result) if result.inconclusive?
      return "different_failure" unless recorded.failed?

      signature(recorded).intersect?(signature(result)) ? "reproduced" : "different_failure"
    end

    def unproven(result)
      return "inconclusive" unless recorded.inconclusive?

      missing(recorded).intersect?(missing(result)) ? "reproduced" : "inconclusive"
    end

    def missing(result)
      result.requirements.reject(&:satisfied).map(&:name) + result.errors.map { |error| error["class"] }
    end

    def signature(result)
      result.assertions.reject(&:passed?).map(&:name) + result.violations.map { |text| text.gsub(/\d+/, "#") }
    end
  end
end
