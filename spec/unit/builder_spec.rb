require "active_job"

RSpec.describe JobGuard::ScenarioBuilder do
  before do
    stub_const("BuilderJob", Class.new(ActiveJob::Base) { def perform(*); end })
    JobGuard.configure { |config| config.adapter = :direct }
  end

  def builder(id = :baseline)
    JobGuard.scenario(id)
  end

  def refusal
    yield
    nil
  rescue JobGuard::DefinitionError => e
    e.message
  end

  it "builds a complete specification" do
    spec = builder(:retry_after_failure).job(BuilderJob, 1, flag: true).fault(:raise_once, checkpoint: :here, error: IOError, attempt: 1)
                                        .expect("x", equals: 1) { 1 }.timeout(5).optional.named("mine").build

    expect(spec).to have_attributes(name: "mine", timeout: 5, optional: true, expected_outcome: :completed, adapter_name: :direct)
    expect(spec.fault).to have_attributes(type: :raise_once, checkpoint: "here", error_class: "IOError", attempt: 1)
  end

  it "explains unknown scenarios and adapters" do
    expect(refusal { builder(:nope) }).to include("unknown scenario", "baseline")
    expect { JobGuard::Adapters.fetch(:nope) }.to raise_error(JobGuard::ConfigurationError, /known adapters: sidekiq/)
  end

  it "refuses things that are not jobs" do
    expect(refusal { builder.job(String) }).to include("neither an Active Job class")
    expect(refusal { builder.job("BuilderJob") }).to include("expects a class")
    expect(refusal { builder.job(Class.new(ActiveJob::Base)) }).to include("needs a name")
  end

  it "refuses arguments Active Job cannot serialize without echoing them" do
    secret = Struct.new(:token).new("super-secret")

    message = refusal { builder.job(BuilderJob, secret) }
    expect(message).to include("cannot be serialized")
    expect(message).not_to include("super-secret")
  end

  it "needs a job and at least one expectation" do
    expect(refusal { builder.expect("x", equals: 1) { 1 }.build }).to include("needs a job")
    expect(refusal { builder.job(BuilderJob).build }).to include("cannot prove anything")
  end

  it "needs a fault where the scenario depends on one" do
    expect(refusal { builder(:retry_after_failure).job(BuilderJob).expect("x", equals: 1) { 1 }.build }).to include(".fault(:raise_once")
  end

  it "refuses faults that do not belong to the scenario" do
    expect(refusal { builder.fault(:raise_once, checkpoint: :a) }).to include("does not take a fault")
    expect(refusal { builder(:worker_interrupt).fault(:kill_worker, checkpoint: :a) }).to include("accepts :terminate_worker")
    expect(refusal { builder(:retry_after_failure).fault(:raise_once, checkpoint: "Bad Name") }).to include("checkpoint names")
    expect(refusal { builder(:retry_after_failure).fault(:raise_once, checkpoint: :a, error: "IOError") }).to include("exception class")
  end

  it "keeps options with the scenarios that use them" do
    expect(refusal { builder.recovery(:manual) }).to include("no recovery step")
    expect(refusal { builder.transaction {} }).to include("does not use a transaction")
    expect(refusal { builder.dependency(env: "URL", plan: [:ok]) }).to include("does not use a dependency")
    expect(refusal { builder(:dependency_failure).dependency(env: "RAILS_ENV", plan: [:ok]) }).to include("not a usable variable name")
    expect(refusal { builder(:dependency_failure).job(BuilderJob).expect("x", equals: 1) { 1 }.build }).to include("needs .dependency")
    calm = builder(:dependency_failure).dependency(env: "URL", plan: [:ok, 200]).job(BuilderJob).expect("x", equals: 1) { 1 }
    expect(refusal { calm.build }).to include("at least one failure")
    expect(refusal { builder.expect_outcome(:fine) }).to include("expected outcome")
    expect(refusal { builder.expect_attempts(0) }).to include("positive Integer")
    expect(refusal { builder.timeout(0) }).to include("timeout must be")
  end

  it "refuses values it cannot use" do
    expect(refusal { builder.job(BuilderJob).job(BuilderJob) }).to include("already has BuilderJob")
    expect(refusal { builder(:retry_after_failure).fault(:raise_once, checkpoint: :a, attempt: 0) }).to include("attempt must be")
    expect(refusal { builder(:retry_after_failure).fault(:raise_once, checkpoint: :a, drain: true) }).to include("drain only applies")
    expect(refusal { builder(:retry_after_failure).fault(:raise_once, checkpoint: :a, error: Class.new(StandardError)) }).to include("named exception class")
    expect(refusal { builder(:hard_kill).recovery(:magic) }).to include("recovery must be one of")
    expect(refusal { builder(:dependency_failure).dependency(env: "URL", plan: [503], timeout_hold: 60) }).to include("timeout_hold")
  end

  it "needs an adapter from somewhere" do
    JobGuard.reset!

    expect(refusal { builder.job(BuilderJob).expect("x", equals: 1) { 1 }.build }).to include("no adapter selected")
  end

  it "accepts arguments directly or lazily, not both" do
    expect(refusal { builder.job(BuilderJob, 1) { [2] } }).to include("not both")
    expect(builder.job(BuilderJob) { [2] }.expect("x", equals: 1) { 1 }.build.target.arguments).to eq([[2], {}])
  end

  it "lets a command line adapter win over the scenario" do
    JobGuard.adapter_override = :sidekiq

    expect(JobGuard.scenario(:baseline, adapter: :solid_queue).job(BuilderJob).expect("x", equals: 1) { 1 }.build.adapter_name).to eq(:sidekiq)
  end
end

RSpec.describe JobGuard::Assertions::Probe do
  def evaluate(comparison, value = nil, &block)
    described_class.new("x", comparison, block || proc { value }).evaluate(nil, timeout: 0.2)
  end

  it "supports each comparison" do
    expect(evaluate({ equals: 1 }, 1)).to be_passed
    expect(evaluate({ equals: 1 }, 2)).not_to be_passed
    expect(evaluate({ at_least: 2 }, 2)).to be_passed
    expect(evaluate({ at_most: 2 }, 3)).not_to be_passed
    expect(evaluate({ between: 1..3 }, 2)).to be_passed
    expect(evaluate({ satisfies: lambda(&:even?) }, 2)).to be_passed
  end

  it "passes observations to blocks that ask for them" do
    probe = described_class.new("x", { equals: 7 }, proc { |observed| observed })

    expect(probe.evaluate(7, timeout: 1)).to be_passed
  end

  it "turns broken probes into probe errors with redacted messages" do
    expect { evaluate({ equals: 1 }) { raise "password=hunter2" } }.to raise_error(JobGuard::ProbeError) { |error|
      expect(error.message).to include("RuntimeError").and(satisfy { |text| !text.include?("hunter2") })
    }
    expect { evaluate({ at_least: 1 }, nil) }.to raise_error(JobGuard::ProbeError, /NoMethodError/)
    expect { evaluate({ equals: 1 }) { sleep } }.to raise_error(JobGuard::ProbeError, /did not finish/)
  end

  it "refuses incomplete definitions" do
    [["x", {}, proc { 1 }], ["x", { equals: 1, at_most: 2 }, proc { 1 }], ["x", { equals: 1 }, nil], [" ", { equals: 1 }, proc { 1 }],
     ["x", { satisfies: 1 }, proc { 1 }], ["x", { between: 1 }, proc { 1 }]].each do |arguments|
      expect { described_class.new(*arguments) }.to raise_error(JobGuard::DefinitionError)
    end
  end
end
