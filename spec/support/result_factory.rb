module ResultFactory
  def build_result(status = :passed, name: "charge once", adapter: "sidekiq", **changes)
    definition = changes.fetch(:definition,
                               { "scenario" => "baseline", "expectations" => [{ "name" => "charges", "comparator" => "equals", "expected" => 1 }] })
    JobGuard::Result.new(
      run_id: "20261224000000-#{SecureRandom.hex(5)}", name: name, scenario: "baseline", catalogue_id: "S01", job_class: "PayJob", argument_count: 1,
      mode: "real_worker", adapter: { "name" => adapter, "version" => "8.1.8", "edition" => nil }, environment: { "ruby" => "3.4.13", "rails" => "8.1.4" },
      configuration: { "timeout_seconds" => 30 }, status: status, job_outcome: "completed", expected_outcome: "completed", optional: false, seed: 7,
      started_at: "2026-12-24T00:00:00Z", finished_at: "2026-12-24T00:00:01Z", duration_ms: 1000, requirements: evidence_for(status), facts: {},
      deliveries: 1, attempts: 1, cleanup_complete: true, assertions: [build_assertion(status == :failed ? 2 : 1)], violations: [], limitations: [],
      errors: errors_for(status), timeline: [], lineage: [], definition: definition,
      fingerprint: { "definition" => JobGuard::Fingerprint.short(definition), "configuration" => "c", "environment" => "e", "revision" => "a" * 40,
                     "source_path" => "spec/jobguard/scenarios.rb", "source_digest" => "d" * 64 }, **changes
    )
  end

  def build_assertion(actual, name: "charges", expected: 1)
    JobGuard::Assertions::Assertion.new(name: name, comparator: "equals", expected: expected, actual: actual, passed: actual == expected)
  end

  def evidence_for(status)
    [JobGuard::Evidence::Requirement.new(name: "the job ran", satisfied: status != :inconclusive, detail: "1 attempt(s)")]
  end

  def errors_for(status)
    category = { unsupported: "unsupported", infrastructure_error: "infrastructure" }[status]
    category ? [{ "category" => category, "class" => "X", "message" => "it broke" }] : []
  end

  def save_report(results, path)
    File.write(path, JobGuard::Reporters::Json.render(Array(results)))
    path
  end

  def workflow_section(steps, unexpected: {})
    entries = steps.map do |job, (expected, observed, outcomes)|
      { "job" => job, "expected" => expected, "observed" => observed, "optional" => false, "from" => [], "after" => [], "uses" => [],
        "outcomes" => outcomes || { "completed" => observed } }
    end
    { "settled" => true, "steps" => entries, "unexpected" => unexpected }
  end

  def lineage_entry(delivery, job, parent: nil, queue: "default")
    { "delivery" => delivery, "parent" => parent, "job" => job, "queue" => queue, "outcome" => "completed", "attempts" => 1 }
  end
end
