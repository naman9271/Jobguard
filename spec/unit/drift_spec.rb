RSpec.describe JobGuard::Drift do
  def drift(before, after, **)
    described_class.new(baseline: Array(before), current: Array(after), **)
  end

  def kinds(before, after, **)
    drift(before, after, **).changes.map { |change| [change.kind, change.level] }
  end

  it "finds nothing between equal reports" do
    expect(drift(build_result, build_result)).to have_attributes(changes: [], exit_code: 0)
  end

  it "names a new duplicate effect and any other broken invariant as regressions" do
    expect(kinds(build_result, build_result(:failed))).to eq([["duplicate_effects", :regression]])
    missing = build_result(:failed, assertions: [build_assertion(0)])
    expect(kinds(build_result, missing)).to eq([["invariant_violated", :regression]])
    expect(drift(build_result, missing).exit_code).to eq(1)
  end

  it "reports a lost retry and changed transaction behaviour by name" do
    before = build_result(attempts: 2)
    after = build_result(:failed, attempts: 1, job_outcome: "failed", assertions: [build_assertion(1)], violations: ["delivery 1 ended as failed"])
    expect(kinds(before, after)).to include(["broken_retry", :regression])

    leaked = build_result(:failed, scenario: "transaction_rollback", assertions: [build_assertion(1)], violations: ["still reached the queue"])
    expect(kinds(build_result, leaked)).to eq([["transaction_behaviour", :regression]])
  end

  it "never reads missing or lost evidence as resolved" do
    %i[inconclusive unsupported infrastructure_error].each do |status|
      expect(kinds(build_result, build_result(status))).to eq([["evidence_lost", :unverified]])
      expect(kinds(build_result(:failed), build_result(status))).to eq([["failure_not_rechecked", :unverified]])
      expect(drift(build_result(:failed), build_result(status)).exit_code).to eq(3)
    end
    expect(kinds([build_result(:failed)], [])).to eq([["missing_scenario", :unverified]])
    expect(drift([build_result], []).exit_code).to eq(3)
    expect(drift([build_result], []).exit_code(allow_unverified: true)).to eq(0)
  end

  it "does not call it a recovery when the expectation was loosened" do
    removed = build_result(definition: { "scenario" => "baseline", "expectations" => [] })
    changed = build_result(definition: { "scenario" => "baseline", "expectations" => [{ "name" => "charges", "comparator" => "at_least", "expected" => 1 }] })

    expect(kinds(build_result(:failed), build_result)).to eq([["recovered", :improvement]])
    expect(kinds(build_result(:failed), changed)).to include(["weaker_definition", :unverified])
    expect(kinds(build_result, removed)).to include(["expectation_removed", :unverified])
  end

  it "keeps known failures apart from new ones" do
    two = [build_assertion(2), build_assertion(0, name: "receipts")]
    expect(kinds(build_result(:failed), build_result(:failed))).to be_empty
    expect(kinds(build_result(:failed), build_result(:failed, assertions: two))).to eq([["invariant_violated", :regression]])
    fixed = [build_assertion(1), build_assertion(0, name: "receipts")]
    expect(kinds(build_result(:failed, assertions: two), build_result(:failed, assertions: fixed))).to eq([["invariant_restored", :improvement]])
  end

  it "treats a new failing scenario as a regression and a new passing one as information" do
    expect(kinds([], build_result(:failed))).to eq([["new_scenario_failed", :regression]])
    expect(kinds([], build_result)).to eq([["new_scenario", :info]])
  end

  it "never calls an undecided result fine" do
    %i[inconclusive unsupported infrastructure_error].each do |status|
      expect(kinds(build_result(status), build_result(status))).to eq([["still_undecided", :unverified]])
      expect(kinds([], build_result(status))).to eq([["new_scenario_undecided", :unverified]])
    end
    skipped = build_result(:unsupported, optional: true)
    expect(drift(skipped, skipped).exit_code).to eq(0)
  end

  it "notices when a known failure got worse or turned around" do
    count = ->(seen) { build_result(:failed, assertions: [build_assertion(1)], violations: ["PackJob was enqueued #{seen} time(s), expected 3"]) }
    charges = ->(seen) { build_result(:failed, assertions: [build_assertion(seen)]) }

    expect(kinds(count.call(0), count.call(9))).to eq([["got_worse", :regression]])
    expect(kinds(count.call(9), count.call(5))).to eq([["failure_changed", :warning]])
    expect(kinds(charges.call(2), charges.call(7))).to eq([["got_worse", :regression]])
    expect(kinds(charges.call(0), charges.call(2))).to eq([["got_worse", :regression]])
    words = [build_assertion("a", expected: "x"), build_assertion("b", expected: "x")].map { |item| build_result(:failed, assertions: [item]) }
    expect(kinds(*words)).to eq([["failure_changed", :warning]])
  end

  it "does not confirm a behaviour that is now checked differently" do
    changed = build_result(definition: { "scenario" => "baseline", "expectations" => [{ "name" => "charges", "comparator" => "at_least", "expected" => 1 }] })
    timeout = build_result(definition: build_result.definition.merge("timeout_seconds" => 5))
    base = build_result(definition: build_result.definition.merge("timeout_seconds" => 9))

    expect(kinds(build_result, changed)).to eq([["definition_changed", :unverified]])
    expect(kinds(base, timeout)).to eq([["definition_changed", :warning]])
    %w[scenario job faults expected_outcome expected_attempts dependency idempotency workflow].each do |key|
      gutted = build_result(definition: base.definition.merge(key => "something else"))
      expect(kinds(build_result(definition: base.definition.merge(key => "before")), gutted)).to eq([["definition_changed", :unverified]]), key
    end
  end

  it "warns about more attempts, other mechanisms, slower runs and changed transactions" do
    after = build_result(attempts: 3, duration_ms: 9000, job_outcome: "discarded", facts: { "retry_mechanism" => "sidekiq", "queue_topology" => "shared" })
    levels = drift(build_result, after)

    expect(levels.changes.map(&:kind)).to contain_exactly("more_attempts", "retry_mechanism", "job_outcome", "slower", "transaction_behaviour")
    expect(levels.exit_code).to eq(0)
    expect(levels.exit_code(strict: true)).to eq(1)
    expect(kinds(build_result(duration_ms: 100), build_result(duration_ms: 900))).to be_empty
    expect { drift([], [], max_slowdown: 1) }.to raise_error(JobGuard::ConfigurationError)
  end

  it "keeps backends apart unless told to compare them, and shows what changed around them" do
    other = build_result(adapter: "good_job", environment: { "ruby" => "4.0.10" })
    expect(kinds(build_result, other)).to contain_exactly(["missing_scenario", :unverified], ["new_scenario", :info])
    expect(kinds(build_result, other, match_adapter: false)).to be_empty
    expect(drift(build_result, other).context.map { |item| item["field"] }).to include("ruby", "rails")
  end

  it "matches repeated names in order and prints every level" do
    before = [build_result, build_result(:failed)]
    after = [build_result(:failed), build_result]
    text = drift(before, after).to_text

    expect(text).to include("Regression (1)", "Improvement (1)", "Reliability got worse")
    expect(drift([], []).to_text).to include("No regression was found")
    expect(drift(before, after).to_h).to include("exit_code" => 1, "format" => "jobguard-drift")
  end

  it "calls a dropped behaviour restored only when the current report still checks it" do
    two = build_result(:failed, assertions: [build_assertion(2), build_assertion(0, name: "receipts")])
    only = build_result(:failed, assertions: [build_assertion(0, name: "receipts")])
    expect(kinds(two, only).map(&:first)).not_to include("invariant_restored")
    rules = build_result(:failed, assertions: [build_assertion(0)], violations: ["ran 3 times"])
    expect(kinds(rules, build_result(:failed, assertions: [build_assertion(0)]))).to eq([["invariant_restored", :improvement]])
  end

  it "blames the retry only when attempts were lost and the job ended differently" do
    failed = ->(**rest) { build_result(:failed, assertions: [build_assertion(0)], **rest) }
    expect(kinds(build_result(attempts: 2), failed.call(attempts: 1)).first).to eq(["invariant_violated", :regression])
    expect(kinds(build_result, failed.call(job_outcome: "failed")).first).to eq(["invariant_violated", :regression])
  end

  it "compares behaviour only between decided results" do
    slow = { attempts: 5, duration_ms: 90_000 }
    expect(kinds(build_result(:inconclusive), build_result(**slow))).to eq([["recovered", :improvement]])
    expect(kinds(build_result, build_result(:inconclusive, **slow))).to eq([["evidence_lost", :unverified]])
  end

  it "gives the reason the current report gives" do
    expect(drift([], build_result(:failed)).to_text).to include("charges: expected 1, observed 2")
    expect(drift(build_result, build_result(:unsupported)).to_text).to include("it broke")
    expect(drift(build_result(:unsupported), build_result(:unsupported)).to_text).to include("is now unsupported: unsupported: it broke")
    before = build_result(facts: { "retry_mechanism" => "sidekiq" })
    expect(drift(before, build_result).to_text).to include("retried by sidekiq before, by nothing now")
  end
end
