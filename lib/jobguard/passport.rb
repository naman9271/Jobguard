module JobGuard
  class Passport
    FORMAT = "jobguard-passport".freeze
    DAY = 86_400
    STATEMENT = "This records what the listed scenarios did when they ran. It does not show that the application is free of other problems.".freeze

    Check = Data.define(:name, :state, :message) do
      def to_h
        { "name" => name, "state" => state.to_s, "message" => message }
      end
    end

    def self.create(results)
      raise ReportError, "the report contains no results" if results.empty?

      doubtful = results.find { |result| Consistency.problems(result).any? }
      raise ReportError, "#{doubtful.name}: #{Consistency.problems(doubtful).first}" if doubtful

      new(Envelope.seal(FORMAT, payload_of(results)))
    end

    def self.payload_of(results)
      {
        "statement" => STATEMENT,
        "summary" => summary_of(results),
        "backends" => results.map { |result| result.adapter.compact.values.join(" ") }.uniq.sort,
        "environments" => results.map(&:environment).uniq,
        "revisions" => results.filter_map { |result| result.fingerprint&.fetch("revision", nil) }.uniq.sort,
        "sources" => results.filter_map { |result| source_of(result) }.uniq,
        "limitations" => results.flat_map(&:limitations).uniq.sort,
        "results" => results.map(&:to_h)
      }
    end

    def self.summary_of(results)
      Status::ALL.to_h { |status| [status.to_s, results.count { |result| result.status == status }] }
    end

    def self.source_of(result)
      fingerprint = result.fingerprint
      { "path" => fingerprint["source_path"], "sha256" => fingerprint["source_digest"] } if fingerprint && fingerprint["source_path"]
    end

    def self.read(path)
      new(Envelope.open(path, FORMAT))
    end

    attr_reader :envelope

    def initialize(envelope)
      @envelope = envelope
    end

    def results
      @results ||= ReportFile.new({ "schema_version" => Result::SCHEMA_VERSION, "results" => envelope.payload["results"] }, label: "passport").results
    end

    def sign(key)
      self.class.new(envelope.sign(key))
    end

    def verify(key: nil, max_age_days: 30, now: Time.now)
      [integrity, signature(key), schema, references, evidence, freshness(max_age_days, now)].compact
    end

    def self.exit_code(checks)
      return 1 if checks.any? { |check| check.state == :failed }

      checks.any? { |check| %i[incomplete unchecked].include?(check.state) } ? 3 : 0
    end

    def self.verdict(checks)
      states = checks.to_h { |check| [check.name, check.state] }
      return "The passport did not pass every check." unless [0, 3].include?(exit_code(checks)) && !states.value?(:incomplete)
      return "The contents are consistent, but the signature was NOT checked. Pass --public-key with a key you trust." if states["signature"] == :unchecked
      return "The contents are consistent. The passport is not signed, so nothing shows who made it." if states["signature"] == :notice

      "The passport is valid and signed by the given key."
    end

    def to_text
      payload = envelope.payload
      created = envelope.document.values_at("created_at", "jobguard_version")
      lines = ["JobGuard passport, created #{created.first} by #{created.last}", "  backends: #{listed(payload["backends"], "unknown")}"]
      lines << "  revisions: #{listed(payload["revisions"], "not recorded")}"
      lines.concat(results.map { |result| "  #{result.status.to_s.tr("_", " ").ljust(20)} #{result.name} [#{result.adapter["name"]}]" })
      lines.concat(Array(payload["limitations"]).map { |item| "  note: #{item}" })
      lines.push(signature_text, STATEMENT)
      "#{Redactor.scrub(lines.map { |line| Redactor.single_line(line) }.join("\n"), limit: 1_000_000)}\n"
    end

    private

    def listed(values, fallback)
      Array(values).empty? ? fallback : Array(values).join(", ")
    end

    def signature_text
      signature = envelope.document["signature"]
      return "  not signed" unless signature
      return "  has a damaged signature" unless signature.is_a?(Hash)

      "  claims to be signed with #{signature["algorithm"]}, key #{signature["key_id"]}; not checked here, use passport verify --public-key"
    end

    def check(name, problem, good, state: :failed)
      problem ? Check.new(name: name, state: state, message: problem) : Check.new(name: name, state: :ok, message: good)
    end

    def integrity
      check("integrity", envelope.intact? ? nil : "the contents do not match the digest; the file was changed or damaged", "the contents match the digest")
    end

    def signature(key)
      if key.nil?
        return Check.new(name: "signature", state: :unchecked, message: "there is a signature, but nothing checked it") if envelope.signed?

        return Check.new(name: "signature", state: :notice, message: "not signed; the digest alone only detects accidental changes")
      end
      return Check.new(name: "signature", state: :failed, message: "the passport is not signed") unless envelope.signed?

      check("signature", envelope.signed_by?(key) ? nil : "the signature does not belong to this key and these contents", "signed by the given key")
    end

    def schema
      results
      check("schema", nil, "#{results.size} result(s) are readable")
    rescue ReportError => e
      @results = []
      check("schema", e.message, nil)
    end

    def references
      problems = results.flat_map { |result| Consistency.problems(result).map { |problem| "#{result.name}: #{problem}" } }
      repeated = results.map(&:run_id).tally.select { |_, count| count > 1 }.keys
      problems << "run #{repeated.first} is listed more than once" if repeated.any?
      problems << "the summary does not match the results" unless envelope.payload["summary"] == self.class.summary_of(results)
      check("references", problems.first, "statuses, definitions and summary agree")
    end

    def evidence
      undecided = results.reject { |result| Drift::DECIDED.include?(result.status) }
      failed = results.count(&:failed?)
      return check("evidence", "#{undecided.size} scenario(s) have no conclusive result", nil, state: :incomplete) if undecided.any?

      check("evidence", failed.positive? ? "#{failed} scenario(s) failed when this passport was made" : nil, "every scenario was conclusive")
    end

    def freshness(days, now)
      times = results.map { |result| Time.iso8601(result.finished_at.to_s) }
      oldest = times.min
      return check("freshness", "no result has a date", nil) if oldest.nil?
      return check("freshness", "a result is dated in the future", nil) if times.max > now + DAY

      age = ((now - oldest) / DAY).floor
      check("freshness", age > days ? "the oldest result is #{age} days old, the limit is #{days}" : nil, "the oldest result is #{age} day(s) old")
    rescue ArgumentError
      check("freshness", "a result has an unreadable date", nil)
    end
  end
end
