require "support/file_queue_adapter"

RSpec.describe JobGuard::Chaos do
  def definition(&block)
    block ||= ->(experiment) { experiment.expect("ok", equals: 1) { 1 } }
    described_class::Definition.new(name: "pay", block: block)
  end

  def chaos(seed: 42, **, &)
    described_class.new(definition(&), seed: seed, **)
  end

  def with_builder(experiment)
    allow(experiment).to receive(:build) { |item| item }
    experiment
  end

  def status(item, &broken)
    build_result(broken.call(item.settings) ? :failed : :passed)
  end

  it "plans the same cases for the same seed" do
    seeds = Array.new(12) { |seed| chaos(seed: seed).plan.map(&:id) }
    expect(chaos(seed: 3).plan.map(&:id)).to eq(seeds[3])
    expect(seeds.uniq.size).to be > 1
  end

  it "covers every pair of settings within the failure budget" do
    [1, 2, 3].each do |budget|
      [[], [:a], %i[a b c]].each do |points|
        plan = chaos(max_scenarios: 500, seed: budget) do |experiment|
          experiment.expect("ok", equals: 1) { 1 }
          experiment.checkpoints(*points).failure_budget(budget).dependency(env: "URL").worker_stops
        end
        cases = plan.plan

        expect(plan.covered).to eq(plan.possible)
        expect(cases.map(&:failures).max).to be <= budget
        expect(cases.map(&:id).uniq.size).to eq(cases.size)
        expect(cases.first.settings).to eq(described_class::DEFAULTS)
        expect(cases).to all(satisfy { |item|
          (item.settings["checkpoint"] == "none") == (item.settings["fault"] == "none" && item.settings["stop"] == "none")
        })
      end
    end
  end

  it "stays within its limits and says what it left out" do
    limited = with_builder(chaos(max_scenarios: 4))
    limited.call { build_result }
    expect(limited.entries.size).to eq(4)
    expect(limited.covered).to be < limited.possible

    now = 0
    timed = with_builder(chaos(max_seconds: 10, clock: -> { now }))
    timed.call { build_result.tap { now += 6 } }
    expect(timed.entries.size).to eq(2)
    expect(timed.to_h["skipped"]).to eq(timed.plan.size - 2)
  end

  it "stops when the job fails without any fault" do
    broken = with_builder(chaos)
    broken.call { build_result(:failed) }
    expect(broken).to be_baseline_broken
    expect(broken.to_text).to include("The first case has no fault")
  end

  it "confirms a failure and finds the smallest case that still fails" do
    twice = ->(settings) { settings["delivery"] == "twice" }
    experiment = with_builder(chaos(max_scenarios: 30, max_failures: 1))
    experiment.call { |item| status(item, &twice) }
    failed = experiment.entries.last

    expect(failed.confirmed).to be(true)
    expect(failed.minimal.settings).to eq(described_class::DEFAULTS.merge("delivery" => "twice"))
    expect(experiment.to_text).to include("failed again when repeated", "smallest failing case")
  end

  it "does not blame the job for a failure that did not repeat" do
    calls = 0
    experiment = with_builder(chaos(max_scenarios: 3, max_failures: 1))
    experiment.call { (calls += 1) == 2 ? build_result(:failed) : build_result }
    expect(experiment.entries.last).to have_attributes(confirmed: false, minimal: nil)
    expect(experiment.to_text).to include("did not fail again")
  end

  it "runs one case again by its id" do
    experiment = with_builder(chaos)
    wanted = experiment.plan.last
    experiment.call(only: wanted.id) { build_result }
    expect(experiment.entries.map { |entry| entry.item.id }).to eq([wanted.id])
    expect { with_builder(chaos).call(only: "x") { build_result } }.to raise_error(JobGuard::ConfigurationError)
  end

  it "needs an invariant and sane limits" do
    expect { chaos(&:transactions).plan }.to raise_error(JobGuard::DefinitionError, /needs .expect/)
    expect { chaos(max_scenarios: 0) }.to raise_error(JobGuard::ConfigurationError)
    expect { chaos(max_scenarios: 501) }.to raise_error(JobGuard::ConfigurationError)
    expect { described_class::Experiment.new.failure_budget(9) }.to raise_error(JobGuard::DefinitionError)
    expect { described_class::Experiment.new.checkpoints("a b") }.to raise_error(JobGuard::DefinitionError)
  end

  it "keeps the state check in the case without a fault" do
    experiment = chaos do |item|
      item.job(OnceJob, "x").idempotent(:payment).accepted { 1 }.state("paid", equals: 1) { 1 }
    end
    JobGuard.configure { |config| config.adapter = :file_queue }
    names = ->(item) { experiment.build(item).build.probes.map(&:name) }
    expect(names.call(experiment.plan.first)).to eq(["accepted effects", "paid"])
    judged = experiment.plan.select { |item| names.call(item).include?("payment: accepted charges") }
    expect(judged).to all(satisfy { |item| item.settings["delivery"] != "once" || item.settings["checkpoint"] == "after_perform" })
    expect(judged).not_to be_empty
    named = chaos { |item| item.job(OnceJob, "x").checkpoints(:charged).after(:charged).idempotent(:email).accepted { 1 } }
    late = named.plan.select { |item| item.settings["checkpoint"] == "charged" && item.settings["fault"] == "raise_once" }
    expect(late).not_to be_empty
    expect(late.map { |item| named.build(item).build.idempotency&.after_points }).to all(eq(["charged"]))
  end

  it "does not pass when the time was up or a case never applied" do
    now = 0
    late = with_builder(chaos(max_seconds: 10, clock: -> { now }))
    late.call { build_result.tap { now += 6 } }
    expect([late.entries.size, late.exit_code, late.to_h["out_of_time"]]).to eq([2, 3, true])
    expect(late.to_text).to include("Out of time", "not a pass")

    now = 0
    waiting = with_builder(chaos(max_seconds: 10, clock: -> { now }))
    now = 1000
    expect(waiting.call { build_result }.entries.size).to eq(waiting.plan.size)
  end

  it "sets a second failure aside when the job never came back to the checkpoint" do
    unmet = JobGuard::Evidence::Requirement.new(name: "raise_times fired at after_charge", satisfied: false, detail: "1 of 2")
    entry = lambda do |fired, **more|
      result = build_result(:inconclusive, requirements: [unmet], facts: { "faults_fired" => fired }, **more)
      described_class::Entry.new(item: nil, result: result, confirmed: nil, minimal: nil)
    end
    expect(entry.call(1)).to be_not_applicable
    expect(entry.call(0)).not_to be_not_applicable
    expect(entry.call(1, assertions: build_result(:failed).assertions)).not_to be_not_applicable
  end
end
