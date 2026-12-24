module JobGuard
  class Result
    SCHEMA_VERSION = 1

    ATTRIBUTES = %i[
      run_id name scenario catalogue_id job_class argument_count mode adapter environment configuration status job_outcome expected_outcome
      optional seed started_at finished_at duration_ms requirements facts deliveries attempts cleanup_complete
      assertions violations limitations errors timeline timeline_notes definition fingerprint lineage dependencies idempotency workflow
    ].freeze

    COLLECTIONS = %i[timeline timeline_notes lineage dependencies].freeze

    def self.load(document)
      data = document.transform_keys(&:to_s)
      evidence = data.fetch("evidence")
      job = data.fetch("job")
      new(
        **%w[
          run_id name scenario catalogue_id mode adapter environment configuration job_outcome optional seed started_at finished_at duration_ms
          violations limitations errors timeline timeline_notes definition fingerprint lineage dependencies idempotency workflow
        ].to_h { |key| [key.to_sym, data[key]] },
        status: data.fetch("status").to_sym, expected_outcome: data["expected_job_outcome"],
        job_class: job["class"], argument_count: job["argument_count"], deliveries: evidence.fetch("deliveries"),
        attempts: evidence.fetch("attempts_observed"), cleanup_complete: evidence.fetch("cleanup_complete"), facts: evidence.fetch("facts"),
        requirements: evidence.fetch("required").map { |item| Evidence::Requirement.new(**item.transform_keys(&:to_sym)) },
        assertions: data.fetch("assertions").map { |item| Assertions::Assertion.new(**item.transform_keys(&:to_sym)) }
      )
    end

    attr_reader(*ATTRIBUTES)
    attr_accessor :report_path

    def self.broken(name:, adapter:, config:, error:)
      now = Time.now.utc.iso8601(3)
      category = error.is_a?(Error) ? error.category : "definition"
      new(
        run_id: Runner.generate_run_id, name: name, adapter: { "name" => adapter, "version" => nil, "edition" => nil },
        environment: Runner.environment(nil), configuration: config.to_h, status: Status::INFRASTRUCTURE_ERROR, optional: false, seed: config.seed,
        started_at: now, finished_at: now, duration_ms: 0, requirements: [], facts: {}, deliveries: 0, attempts: 0, cleanup_complete: true,
        assertions: [], violations: [], limitations: [], errors: [{ "category" => category }.merge(Redactor.error(error))], timeline: []
      )
    end

    def self.unavailable(adapter:, message:)
      broken(name: "every scenario", adapter: adapter, config: Configuration.new, error: Error.new(message))
    end

    def initialize(**attributes)
      unknown = attributes.keys - ATTRIBUTES
      raise ArgumentError, "unknown result attributes: #{unknown.join(", ")}" if unknown.any?

      ATTRIBUTES.each { |name| instance_variable_set(:"@#{name}", attributes[name]) }
      COLLECTIONS.each { |name| instance_variable_set(:"@#{name}", []) if public_send(name).nil? }
      raise ArgumentError, "unknown status #{status.inspect}" unless Status::ALL.include?(status)
    end

    def success?
      status == Status::PASSED
    end

    Status::ALL.each do |name|
      define_method(:"#{name}?") { status == name }
    end

    def skipped?
      optional && unsupported?
    end

    def exit_code
      Status.exit_code(status, optional: optional)
    end

    def with(**changes)
      copy = self.class.new(**ATTRIBUTES.to_h { |name| [name, public_send(name)] }, **changes)
      copy.report_path = report_path
      copy
    end

    def reasons
      errors.map { |error| "#{error["category"]}: #{error["message"]}" } +
        violations +
        assertions.reject(&:passed?).map { |item| describe(item) } +
        requirements.reject(&:satisfied).map { |item| ["missing evidence: #{item.name}", item.detail].compact.join(" — ") }
    end

    def describe(assertion)
      item = assertion.to_h
      comparator = item["comparator"].tr("_", " ")
      expected = comparator == "equals" ? item["expected"].inspect : "#{comparator} #{item["expected"].inspect}"
      "#{item["name"]}: expected #{expected}, observed #{item["actual"].inspect}"
    end

    def to_h
      Redactor.deep(
        {
          schema_version: SCHEMA_VERSION, jobguard_version: VERSION, run_id: run_id, name: name, scenario: scenario,
          catalogue_id: catalogue_id, job: { class: job_class, argument_count: argument_count }, mode: mode, adapter: adapter,
          environment: environment, configuration: configuration, status: status, job_outcome: job_outcome,
          expected_job_outcome: expected_outcome, optional: optional, seed: seed, started_at: started_at, finished_at: finished_at,
          duration_ms: duration_ms, evidence: evidence, assertions: assertions.map(&:to_h), violations: violations,
          limitations: limitations, errors: errors, timeline: timeline,
          timeline_notes: timeline_notes, definition: definition, fingerprint: fingerprint, lineage: lineage,
          dependencies: dependencies, idempotency: idempotency, workflow: workflow
        }
      ).merge("run_id" => run_id, "started_at" => started_at, "finished_at" => finished_at, "fingerprint" => fingerprint)
    end

    def inspect
      "#<JobGuard::Result #{status} #{name.inspect}#{" — #{Redactor.scrub(reasons.join("; "))}" if reasons.any?}>"
    end

    private

    def evidence
      {
        deliveries: deliveries, attempts_observed: attempts, cleanup_complete: cleanup_complete,
        required: requirements.map(&:to_h), facts: facts
      }
    end
  end
end
