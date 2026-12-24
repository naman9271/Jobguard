require "json"

module JobGuard
  class ReportFile
    MAX_BYTES = 64 * 1024 * 1024
    MAX_NESTING = 40
    REQUIRED = {
      "run_id" => String, "name" => String, "job" => Hash, "adapter" => Hash, "environment" => Hash, "configuration" => Hash, "status" => String,
      "duration_ms" => Integer, "evidence" => Hash, "assertions" => Array, "violations" => Array, "limitations" => Array, "errors" => Array, "timeline" => Array
    }.freeze
    LISTS = %w[timeline_notes lineage dependencies].freeze
    SECTIONS = %w[definition fingerprint idempotency workflow].freeze
    ENTRIES = {
      "assertions" => %w[name comparator expected actual passed], "errors" => %w[category class message], "timeline" => %w[event at_ms source],
      "lineage" => %w[delivery parent job queue outcome attempts], "dependencies" => %w[name requests failed accepted effects distinct_keys]
    }.freeze

    attr_reader :results, :generated_at, :version

    def self.read(path)
      new(parse(path), label: File.basename(path))
    end

    def self.parse(path)
      full = File.expand_path(path)
      raise ReportError, "#{path} does not exist" unless File.file?(full)
      raise ReportError, "#{path} is larger than #{MAX_BYTES / 1024 / 1024} MB" if File.size(full) > MAX_BYTES

      document = JSON.parse(File.read(full, encoding: Encoding::UTF_8), max_nesting: MAX_NESTING, object_class: UniqueKeys)
      raise ReportError, "#{path} contains a number that is too large" unless finite?(document)

      document
    rescue JSON::ParserError, EncodingError
      raise ReportError, "#{path} is not valid JSON"
    end

    def self.finite?(value)
      case value
      when Hash then value.values.all? { |item| finite?(item) }
      when Array then value.all? { |item| finite?(item) }
      when Float then value.finite?
      else true
      end
    end

    class UniqueKeys < Hash
      def []=(key, value)
        raise ReportError, "the file names #{key.inspect} twice in one place" if key?(key)

        super
      end
    end

    def initialize(document, label: "report")
      @label = label
      raise ReportError, "#{label} is not a JobGuard report" unless document.is_a?(Hash)

      @generated_at = document["generated_at"] || document["finished_at"]
      @version = document["jobguard_version"]
      @results = documents(document).map { |item| load_result(item) }
    end

    private

    def documents(document)
      return [document] if document.key?("run_id")

      verify_version!(document)
      list = document["results"] || Array(document["adapters"]).grep(Hash).flat_map { |item| results_of(item) }
      raise ReportError, "#{@label} contains no results" unless list.is_a?(Array) && list.any? && list.all?(Hash)

      list
    end

    def results_of(item)
      return item["results"] if item["error"].nil?

      [Result.unavailable(adapter: item["name"].to_s, message: item["error"].to_s).to_h, *item["results"]]
    end

    def load_result(item)
      verify_version!(item)
      wrong = REQUIRED.reject { |key, type| item[key].is_a?(type) }.keys
      wrong += LISTS.reject { |key| item[key].nil? || item[key].is_a?(Array) }
      wrong += SECTIONS.reject { |key| item[key].nil? || item[key].is_a?(Hash) }
      wrong += ENTRIES.reject { |key, fields| entries?(item[key], fields) }.keys
      raise ReportError, "#{@label} has a result with missing or damaged fields: #{wrong.uniq.join(", ")}" if wrong.any?
      raise ReportError, "#{@label} has an unknown status" unless Status::ALL.map(&:to_s).include?(item["status"])
      raise ReportError, "#{@label} has a result with an invalid run_id" unless item["run_id"].match?(Runner::RUN_ID)

      Result.load(flat(item)).tap { |result| verify_evidence!(result) }
    rescue KeyError, ArgumentError, TypeError, NoMethodError
      raise ReportError, "#{@label} has a result with missing or damaged fields"
    end

    def flat(value)
      case value
      when Hash then value.to_h { |key, item| [Redactor.single_line(key), flat(item)] }
      when Array then value.map { |item| flat(item) }
      when String then Redactor.single_line(value)
      else value
      end
    end

    def verify_evidence!(result)
      problems = Consistency.status_problems(result) + Consistency.assertion_problems(result)
      raise ReportError, "#{@label} contradicts itself in #{result.name.inspect}: #{problems.join("; ")}" if problems.any?
    end

    def entries?(list, fields)
      Array(list).all? { |entry| entry.is_a?(Hash) && fields.all? { |field| entry.key?(field) } }
    end

    def verify_version!(document)
      return if document["schema_version"] == Result::SCHEMA_VERSION

      raise ReportError, "#{@label} uses schema version #{document["schema_version"].inspect}; this JobGuard reads version #{Result::SCHEMA_VERSION}"
    end
  end
end
