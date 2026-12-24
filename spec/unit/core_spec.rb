RSpec.describe JobGuard::Deadline do
  let(:time) { [100.0] }
  let(:clock) { -> { time.first } }

  it "counts down on the given clock" do
    deadline = described_class.after(10, clock: clock)
    time[0] = 104.0

    expect(deadline.remaining).to eq(6.0)
    expect(deadline).not_to be_expired
  end

  it "expires and raises with its label" do
    deadline = described_class.after(10, label: "worker boot", clock: clock)
    time[0] = 111.0

    expect(deadline).to be_expired
    expect { deadline.check! }.to raise_error(JobGuard::DeadlineExceeded, "worker boot exceeded its 10s deadline")
  end

  it "returns the first truthy value" do
    values = [nil, false, :ready]

    expect(described_class.after(1).wait_until(interval: 0.001) { values.shift }).to eq(:ready)
  end

  it "gives up in bounded time" do
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    expect(described_class.after(0.05).wait_until(interval: 0.01) { false }).to be_nil
    expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 1
    expect { described_class.after(0.02).wait_until!(interval: 0.01) { false } }.to raise_error(JobGuard::DeadlineExceeded)
  end

  it "refuses endless or negative limits" do
    [0, -1, Float::INFINITY].each { |value| expect { described_class.after(value) }.to raise_error(ArgumentError) }
  end
end

RSpec.describe JobGuard::Lifecycle do
  subject(:lifecycle) { described_class.new }

  def walk(*states)
    states.each { |state| lifecycle.advance(state) }
  end

  it "follows the documented path" do
    walk(:validated, :ready, :running, :evaluating, :cleaning)
    lifecycle.finish(:passed, cleanup_succeeded: true)

    expect(lifecycle).to be_terminal
    expect(lifecycle.history).to eq(%i[created validated ready running evaluating cleaning passed])
  end

  it "can always reach cleaning" do
    %i[validated ready running].each_with_object([]) do |state, seen|
      machine = described_class.new
      (seen << state).each { |step| machine.advance(step) }
      expect { machine.advance(:cleaning) }.not_to raise_error
    end
  end

  it "refuses to skip steps or leave a final state" do
    expect { lifecycle.advance(:running) }.to raise_error(JobGuard::LifecycleError)
    walk(:cleaning)
    lifecycle.finish(:failed, cleanup_succeeded: true)
    expect { lifecycle.advance(:cleaning) }.to raise_error(JobGuard::LifecycleError)
  end

  it "only finishes as an infrastructure error when cleanup failed" do
    walk(:cleaning)

    expect { lifecycle.finish(:passed, cleanup_succeeded: false) }.to raise_error(JobGuard::LifecycleError, /failed cleanup/)
    expect { lifecycle.finish(:infrastructure_error, cleanup_succeeded: false) }.not_to raise_error
  end
end

RSpec.describe JobGuard::Status do
  it "maps every status to its exit code" do
    codes = described_class::ALL.to_h { |status| [status, described_class.exit_code(status)] }

    expect(codes).to eq(passed: 0, failed: 1, inconclusive: 3, unsupported: 2, infrastructure_error: 2)
  end

  it "forgives only optional unsupported scenarios" do
    expect(described_class.exit_code(:unsupported, optional: true)).to eq(0)
    expect(described_class.exit_code(:failed, optional: true)).to eq(1)
    expect(described_class.exit_code(:inconclusive, optional: true)).to eq(3)
  end

  it "combines codes with 2 over 3 over 1 over 0" do
    expect(described_class.combine([0, 1, 3, 2])).to eq(2)
    expect(described_class.combine([0, 1, 3])).to eq(3)
    expect(described_class.combine([0, 1])).to eq(1)
    expect(described_class.combine([0, 0])).to eq(0)
    expect(described_class.combine([])).to eq(2)
  end
end

RSpec.describe JobGuard::Capabilities do
  subject(:capabilities) do
    described_class.new(adapter: :demo, version: "2.0", tested_versions: ["1.0"], features: { native_jobs: true }) do |entry|
      entry.support(:baseline)
      entry.reject(:hard_kill, note: "too dangerous")
    end
  end

  it "treats undeclared scenarios as unsupported and says so" do
    expect(capabilities).to be_supports(:baseline)
    expect(capabilities).not_to be_supports(:concurrent_replay)
    expect(capabilities[:concurrent_replay].note).to include("not declared")
    expect(capabilities[:hard_kill].note).to eq("too dangerous")
  end

  it "lists every scenario and reports untested versions" do
    expect(capabilities.to_h["scenarios"].size).to eq(JobGuard::Scenarios.ids.size)
    expect(capabilities.to_h["tested_version"]).to be(false)
    expect(capabilities.feature?(:native_jobs)).to be(true)
  end
end
