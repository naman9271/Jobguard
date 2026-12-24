RSpec.describe JobGuard::Settlement do
  let(:journal) { JobGuard::Infrastructure::EventJournal.create(File.join(workspace, "journal"), run_id: "r") }
  let(:handle) { JobGuard::Adapters::DeliveryHandle.new(ordinal: 1, id: "d", backend_id: nil, kind: :active_job) }
  let(:now) { [0.0] }
  let(:state) { { current: :absent } }
  let(:session) do
    JobGuard::Session.new(run_id: "r", config: build_config(settle_seconds: 1, recovery_window_seconds: 5), spec: nil, adapter: nil).tap do |session|
      session.deliveries << handle
      allow(session).to receive(:journal).and_return(journal)
      allow(session).to receive(:observe) { JobGuard::Adapters::Observation.of(state[:current], state[:detail]) }
    end
  end
  let(:settlement) { described_class.new(session, clock: -> { now[0] }) }

  def attempt(id, ending = nil)
    journal.append("attempt_started", attempt_id: id, delivery_id: "d")
    journal.append(ending, attempt_id: id, delivery_id: "d") if ending
  end

  def outcome(after: 0)
    now[0] += after
    settlement.outcome(handle)
  end

  it "does not wait for a backend retry that has already started" do
    attempt("one", "attempt_failed")
    attempt("two")
    state.update(current: :retrying, detail: "sidekiq")
    expect(outcome).to be_nil

    journal.append("attempt_finished", attempt_id: "two", delivery_id: "d")
    state.update(current: :absent, detail: nil)
    expect(outcome).to eq(:completed)
  end

  it "waits for a backend retry between the retry set and the worker" do
    attempt("one", "attempt_failed")
    state.update(current: :retrying, detail: "sidekiq")
    outcome
    state.update(current: :absent, detail: nil)

    expect([outcome, outcome(after: 60)]).to eq([nil, nil])
    expect(journal.events("retry_observed").size).to eq(1)
  end

  it "needs a failure to stay final for the settle window" do
    attempt("one", "attempt_failed")

    expect([outcome, outcome(after: 0.5), outcome(after: 0.6)]).to eq([nil, nil, :failed])
  end

  it "calls a job missing only after the recovery window" do
    expect([outcome, outcome(after: 4), outcome(after: 2)]).to eq([nil, nil, :missing])
  end

  it "keeps a running attempt open until its process is known to be gone" do
    attempt("one")
    expect([outcome, outcome(after: 60)]).to eq([nil, nil])

    journal.append("worker_stopped", gone_pid: Process.pid)
    expect([outcome, outcome(after: 6)]).to eq([nil, :lost])
  end

  it "tells a job that was dropped before it ran from one that vanished" do
    state.update(current: :finished)
    expect([outcome, outcome(after: 6)]).to eq([nil, :discarded])
    state.update(current: :absent)
    expect([outcome, outcome(after: 6)]).to eq([nil, :missing])
  end

  it "accepts the word of the backend for a job whose worker was stopped" do
    attempt("one", "attempt_interrupted")
    state.update(current: :finished)
    expect(outcome).to eq(:completed)
    state.update(current: :pending)
    expect([outcome, outcome(after: 60)]).to eq([nil, nil])
  end

  it "takes the word of the backend that a job failed" do
    attempt("one", "attempt_failed")
    state.update(current: :failed)
    expect(outcome).to eq(:failed)
    journal.append("job_discarded", delivery_id: "d")
    expect(outcome).to eq(:discarded)
  end

  it "recognises a job that was discarded before any attempt" do
    journal.append("job_discarded", delivery_id: "d")
    expect([outcome, outcome(after: 1.5)]).to eq([nil, :discarded])
  end

  it "ignores a discard that is older than the last attempt" do
    journal.append("job_discarded", delivery_id: "d")
    attempt("one", "attempt_failed")
    expect([outcome, outcome(after: 1.5)]).to eq([nil, :failed])
  end

  it "closes only the attempts of the process that is gone, and each attempt once" do
    attempt("one")
    journal.append("worker_stopped", gone_pid: Process.pid + 1)
    expect(session.attempts(handle).first).to be_running
    journal.append("attempt_failed", attempt_id: "one", delivery_id: "d")
    journal.append("worker_stopped", gone_pid: Process.pid)
    journal.append("attempt_finished", attempt_id: "one", delivery_id: "d")
    expect(session.attempts(handle).first).to be_failed
  end
end
