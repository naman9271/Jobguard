require "active_job"

RSpec.describe JobGuard::RetryPolicy do
  before do
    stub_const("Flaky", Class.new(StandardError))
    allow_any_instance_of(described_class).to receive(:sidekiq_policy).and_return(backend)
  end

  let(:backend) { { "attempts" => 2, "source" => "Sidekiq retries up to 2 time(s)", "queue" => nil } }

  def job(&)
    stub_const("PolicyJob", Class.new(ActiveJob::Base, &))
  end

  def policy(adapter = "solid_queue", results: [], &)
    described_class.new(job(&), adapter: adapter, results: results)
  end

  def kinds(policy)
    policy.findings.map(&:kind)
  end

  it "reads retry_on and discard_on as declared" do
    found = policy do
      retry_on Flaky, wait: 2, attempts: 4, queue: "low"
      discard_on ArgumentError
      rescue_from(IOError) { nil }
    end
    expect(found.rules.map(&:to_h)).to eq(
      [
        { "kind" => "retry", "exceptions" => ["Flaky"], "attempts" => 4, "wait" => 2.0, "queue" => "low", "handled" => false },
        { "kind" => "discard", "exceptions" => ["ArgumentError"], "attempts" => 1, "wait" => nil, "queue" => nil, "handled" => false },
        { "kind" => "custom", "exceptions" => ["IOError"], "attempts" => "unknown", "wait" => nil, "queue" => nil, "handled" => false }
      ]
    )
    expect([found.max_attempts("Flaky"), found.max_attempts("ArgumentError"), found.max_attempts("IOError"), found.max_attempts]).to eq([4, 1, "unknown", 1])
    expect(kinds(found)).to eq(["queue_change"])
    expect(found.to_text).to include("retry_on Flaky, 4 attempt(s), wait 2.0, queue low", "its own code", "nothing yet")
  end

  it "adds backend retries only when the error reaches the backend" do
    open = policy("sidekiq") { retry_on StandardError, attempts: 3 }
    expect(open.max_attempts).to eq(5)
    expect(kinds(open)).to eq(["nested_retries"])
    handled = policy("sidekiq") { retry_on(StandardError, attempts: 3) { nil } }
    expect(handled.max_attempts).to eq(3)
    expect(kinds(handled)).to be_empty
  end

  it "finds missing, unlimited, hidden and excessive retries" do
    expect(kinds(policy)).to eq(["never_retries"])
    expect(kinds(policy { retry_on StandardError, attempts: :unlimited })).to eq(["unbounded"])
    expect(policy { retry_on StandardError, attempts: :unlimited }.max_attempts).to eq("unlimited")
    hidden = policy do
      retry_on Flaky, attempts: 3
      discard_on StandardError
    end
    expect(kinds(hidden)).to include("conflict")
    expect(hidden.max_attempts("Flaky")).to eq(1)
    expect(kinds(policy { retry_on StandardError, attempts: 50 })).to eq(["many_attempts"])
  end

  it "does not guess for a backend it does not know" do
    unknown = policy("direct") { retry_on Flaky, attempts: 2 }
    expect(unknown.max_attempts).to eq("unknown")
    expect(unknown.max_attempts("Flaky")).to eq("unknown")
    expect(kinds(unknown)).to be_empty
  end

  it "compares declared with observed attempts of the same job and backend" do
    seen = ->(attempts, **changes) { build_result(job_class: "PolicyJob", adapter: "solid_queue", scenario: "retry_exhaustion", attempts: attempts, **changes) }
    declared = proc { retry_on StandardError, attempts: 3, wait: 1 }

    expect(kinds(policy(results: [seen.call(3)], &declared))).to be_empty
    expect(kinds(policy(results: [seen.call(5)], &declared))).to eq(["unexpected_attempts"])
    expect(kinds(policy(results: [build_result(:inconclusive, job_class: "PolicyJob", adapter: "solid_queue", scenario: "retry_exhaustion", attempts: 9)],
                        &declared))).to be_empty
    other = policy(results: [build_result(job_class: "PolicyJob", adapter: "good_job", attempts: 9)], &declared)
    expect(other.observations).to be_empty
    waits = [{ "event" => "retry_observed", "at_ms" => 1, "source" => "worker", "wait" => 1.5 }]
    expect(policy(results: [seen.call(3, timeline: waits)], &declared).to_h["observed"].first).to include("waits" => [1.5], "attempts" => 3)
  end
end
