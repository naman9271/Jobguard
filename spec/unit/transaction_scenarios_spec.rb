RSpec.describe "judging an enqueue inside a transaction" do
  let(:journal) { JobGuard::Infrastructure::EventJournal.create(File.join(workspace, "journal"), run_id: "r") }
  let(:handle) { JobGuard::Adapters::DeliveryHandle.new(ordinal: 1, id: "d", backend_id: nil, kind: :active_job) }
  let(:job) { Class.new { def self.enqueue_after_transaction_commit = :default } }
  let(:target) { Struct.new(:job_class, :class_name).new(job, "PayJob") }
  let(:state) { { during: :absent, after: :absent } }
  let(:workers) { [] }
  let(:config) { build_config(transaction_hold_seconds: 0.02, negative_window_seconds: 0.02, poll_interval_seconds: 0.005) }
  let(:session) do
    adapter = Struct.new(:topology) { def real_worker? = true }.new("shared")
    JobGuard::Session.new(run_id: "r", config: config, spec: nil, adapter: adapter).tap do |session|
      allow(session).to receive_messages(journal: journal, supervisor: Struct.new(:workers).new(workers), settle: :completed)
      allow(session).to receive(:deliver) do
        session.deliveries << handle
        handle
      end
      allow(session).to receive(:observe_from_another_connection) { JobGuard::Adapters::Observation.of(state[:during]) }
      allow(session).to receive(:observe) { JobGuard::Adapters::Observation.of(state[:after]) }
    end
  end

  before do
    stub_const("ActiveRecord::Rollback", Class.new(StandardError))
    stub_const("ActiveRecord::Base", Class.new do
      def self.transaction
        yield
      rescue ActiveRecord::Rollback
        nil
      end
    end)
  end

  def judge(scenario)
    spec = Struct.new(:target, :transaction, :expected_outcome, :expected_attempts).new(target, nil, :any, nil)
    scenario.new(spec).execute(session)
    session.evidence
  end

  it "reports a job that workers could see before the commit even when none started it" do
    state[:during] = :pending
    expect(judge(JobGuard::Scenarios::TransactionCommit).violations).to eq(["the job was visible to workers before the transaction committed"])
    expect(session.evidence.facts).to include("queued_before_transaction_end" => true, "enqueue_after_transaction_commit" => "default")
  end

  it "refuses expectations that a rollback cannot meet" do
    build = ->(outcome, attempts) { JobGuard::Scenarios::TransactionRollback.new(Struct.new(:expected_outcome, :expected_attempts).new(outcome, attempts)) }
    expect { build.call(:not_enqueued, nil).validate! }.not_to raise_error
    expect { build.call(:completed, nil).validate! }.to raise_error(JobGuard::DefinitionError, /never to be enqueued/)
    expect { build.call(:not_enqueued, 3).validate! }.to raise_error(JobGuard::DefinitionError)
  end

  it "reports a job that started before the commit" do
    journal.append("attempt_started", attempt_id: "a", delivery_id: "d")
    expect(judge(JobGuard::Scenarios::TransactionCommit).violations).to eq(["the worker started the job before the transaction committed"])
  end

  it "accepts a job that stayed hidden until the commit" do
    expect(judge(JobGuard::Scenarios::TransactionCommit).violations).to be_empty
    expect(session.evidence.facts).to include("queued_before_transaction_end" => false, "queue_topology" => "shared")
  end

  it "reports a job that only appears after the rollback" do
    state[:after] = :scheduled
    expect(judge(JobGuard::Scenarios::TransactionRollback).violations).to eq(["a job enqueued in a rolled back transaction still reached the queue"])
  end

  it "reports a job that was visible during the transaction and is gone again" do
    state[:during] = :pending
    expect(judge(JobGuard::Scenarios::TransactionRollback).violations.size).to eq(1)
  end

  it "calls the job not enqueued when nothing appeared in the window" do
    expect(judge(JobGuard::Scenarios::TransactionRollback).violations).to be_empty
    expect(session.outcomes).to eq("d" => :not_enqueued)
  end

  it "keeps the transaction open for the whole hold time" do
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    state[:during] = :pending
    judge(JobGuard::Scenarios::TransactionRollback)
    expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be >= 0.02
  end

  it "proves no absence when one of the workers died during the window" do
    worker = Struct.new(:leader_alive?)
    workers.push(worker.new(true), worker.new(false))
    expect(judge(JobGuard::Scenarios::TransactionRollback).missing.map(&:name)).to eq(["the worker stayed available during the window"])
  end
end
