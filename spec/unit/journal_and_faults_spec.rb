RSpec.describe JobGuard::Infrastructure::EventJournal do
  let(:path) { File.join(workspace, "journal.jsonl") }

  it "keeps appends from many processes intact and ordered" do
    journal = described_class.create(path, run_id: "run")
    pids = Array.new(4) do |worker|
      fork do
        50.times { |index| journal.append("probe_observed", worker: worker, index: index) }
        exit!(0)
      end
    end
    pids.each { |pid| Process.wait(pid) }

    events = journal.events
    expect(events.size).to eq(200)
    expect(events.map(&:index)).to eq((0...200).to_a)
    4.times { |worker| expect(events.select { |event| event["worker"] == worker }.map { |event| event["index"] }).to eq((0...50).to_a) }
  end

  it "survives a line cut off by a dying process" do
    journal = described_class.create(path, run_id: "run")
    journal.append("enqueued")
    File.open(path, "a") { |file| file.write('{"run_id":"run","type":"attempt_') }
    journal.append("worker_ready")

    expect(journal.events.map(&:type)).to eq(%w[enqueued worker_ready])
  end

  it "stops growing at its limit and says so" do
    stub_const("#{described_class}::MAX_BYTES", 1_000)
    journal = described_class.create(path, run_id: "run")
    100.times { journal.append("checkpoint_reached") }

    expect(File.size(path)).to be < 1_300
    expect { journal.verify_size! }.to raise_error(JobGuard::JournalLimitError)
  end

  it "ignores events of another run" do
    journal = described_class.create(path, run_id: "mine")
    described_class.new(path, run_id: "other", source: "worker").append("enqueued")

    expect(journal.events).to be_empty
  end

  it "refuses unknown event types and existing files" do
    journal = described_class.create(path, run_id: "run")

    expect { journal.append("made_up") }.to raise_error(ArgumentError)
    expect { described_class.create(path, run_id: "run") }.to raise_error(Errno::EEXIST)
  end
end

RSpec.describe JobGuard::Faults::Plan do
  def fault(**changes)
    JobGuard::Faults::Fault.new(
      id: "f", type: "raise_once", checkpoint: "after_effect", job_class: "PayJob", limit: 1, attempt: nil,
      error_class: nil, parties: nil, hold_seconds: 0.2, expires_at: (Time.now + 60).utc.iso8601, **changes
    )
  end

  def attempt(id: "a", execution: 1, job_class: "PayJob")
    JobGuard::Worker::Attempt.new(id: id, delivery_id: "d", job_class: job_class, execution: execution)
  end

  before { require "jobguard/worker/runtime" }

  it "lets exactly one of many processes claim a one-shot fault" do
    plan = described_class.new(run_id: "r", directory: workspace, faults: [fault])
    reader, writer = IO.pipe
    pids = Array.new(8) do
      fork do
        writer.write("1") if plan.claim(plan.faults.first)
        exit!(0)
      end
    end
    pids.each { |pid| Process.wait(pid) }
    writer.close

    expect(reader.read).to eq("1")
  end

  it "always fires when there is no limit" do
    plan = described_class.new(run_id: "r", directory: workspace)

    expect(Array.new(3) { plan.claim(fault(limit: nil)) }).to all(be(true))
  end

  it "matches checkpoint, job class, attempt number and expiry" do
    expect(fault).to be_applies_to("after_effect", attempt)
    expect(fault).not_to be_applies_to("other", attempt)
    expect(fault).not_to be_applies_to("after_effect", attempt(job_class: "ChildJob"))
    expect(fault).not_to be_applies_to("after_effect", nil)
    expect(fault(attempt: 2)).not_to be_applies_to("after_effect", attempt)
    expect(fault(attempt: 2)).to be_applies_to("after_effect", attempt(execution: 2))
    expect(fault(expires_at: (Time.now - 1).utc.iso8601)).not_to be_applies_to("after_effect", attempt)
  end

  it "round trips through its file" do
    path = File.join(workspace, "plan.json")
    described_class.new(run_id: "r", directory: workspace, faults: [fault]).write(path)

    expect(described_class.load(path)).to have_attributes(run_id: "r", faults: [fault])
  end

  it "refuses checkpoint names that are not plain identifiers" do
    ["", "../etc", "Has Space", "a" * 80].each do |name|
      expect { described_class.checkpoint_name!(name) }.to raise_error(JobGuard::DefinitionError)
    end
  end

  describe JobGuard::Faults::Checkpoint do
    let(:journal) { JobGuard::Infrastructure::EventJournal.create(File.join(workspace, "j"), run_id: "r") }

    def checkpoint(*faults)
      described_class.new(plan: JobGuard::Faults::Plan.new(run_id: "r", directory: workspace, faults: faults), journal: journal)
    end

    it "raises once with the requested error" do
      point = checkpoint(fault(error_class: "IOError"))

      expect { point.reach(:after_effect, attempt) }.to raise_error(IOError, /injected fault/)
      expect { point.reach(:after_effect, attempt(id: "b")) }.not_to raise_error
      expect(journal.events("fault_triggered").size).to eq(1)
    end

    it "stops waiting when a hold is never released" do
      checkpoint(fault(type: "kill_worker", hold_seconds: 0.05)).reach(:after_effect, attempt)

      expect(journal.events.map(&:type)).to include("hold_expired")
    end

    it "opens a barrier only when everyone arrived" do
      point = checkpoint(fault(type: "barrier", limit: nil, parties: 2, hold_seconds: 2))
      %w[a b].map { |id| Thread.new { point.reach(:after_effect, attempt(id: id)) } }.each(&:join)

      expect(journal.events("barrier_released").size).to eq(2)
    end

    it "records a barrier that nobody else reached" do
      checkpoint(fault(type: "barrier", limit: nil, parties: 2, hold_seconds: 0.05)).reach(:after_effect, attempt)

      expect(journal.events("barrier_timeout").size).to eq(1)
    end
  end
end

RSpec.describe "JobGuard.checkpoint" do
  it "does nothing outside a JobGuard worker" do
    expect(JobGuard.checkpoint(:anything)).to be_nil
  end
end
