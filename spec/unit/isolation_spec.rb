require "support/file_queue_adapter"
require "jobguard/adapters/sidekiq"

RSpec.describe "isolation from jobs and signals of others" do
  let(:config) { build_config(adapter: :file_queue, timeout_seconds: 5, settle_seconds: 0.1, recovery_window_seconds: 0.3, teardown_timeout_seconds: 3) }

  around do |example|
    FileQueue.directory = File.join(workspace, "queue")
    FileUtils.mkdir_p(FileQueue.directory)
    with_env("FILE_QUEUE_DIR" => FileQueue.directory) { example.run }
  end

  def event(type, index, **data)
    JobGuard::Infrastructure::EventJournal::Event.new(index: index, type: type, at: "", pid: 1, source: "worker", data: data.transform_keys(&:to_s))
  end

  describe JobGuard::Adapters::Sidekiq do
    let(:adapter) { described_class.new }

    it "reads only the queue of the run, whatever the application configured" do
      capsule = Struct.new(:queues)
      settings = Struct.new(:capsules) do
        def queues=(names)
          capsules["default"].queues = names
        end
      end.new({ "default" => capsule.new(%w[default low]), "unsafe" => capsule.new(%w[payments]) })
      adapter.send(:restrict_queues!, settings, "jobguard_1")

      expect(settings.capsules.values.map(&:queues)).to eq([%w[jobguard_1]])
    end

    it "looks for a job ID only in the wrapper of an Active Job" do
      entry = Struct.new(:jid, :item) { def [](key) = item[key] }
      wrapped = entry.new("1", { "wrapped" => "PayJob", "args" => [{ "job_id" => "own" }] })
      native = entry.new("2", { "args" => [{ "job_id" => "own" }] })

      expect([wrapped, native].map { |item| adapter.send(:job_ids, item) }).to eq([%w[1 own], %w[2]])
    end

    it "changes the retry queue of its own jobs only" do
      seen = []
      middleware = described_class::ClientMiddleware.new("jobguard_1", nil, ->(queue) { seen << queue })
      own = { "jid" => "1", "queue" => "jobguard_1", "retry_queue" => "low" }
      foreign = { "jid" => "2", "queue" => "default", "retry_queue" => "low" }
      [own, foreign].each { |job| middleware.call(nil, job, nil, nil) { job } }

      expect(own["retry_queue"]).to eq("jobguard_1")
      expect(foreign["retry_queue"]).to eq("low")
      expect(seen).to eq(["low"])
    end
  end

  it "never treats a job as its own because the worker ran it" do
    delivery = JobGuard::Adapters::DeliveryHandle.new(ordinal: 1, id: "root", backend_id: nil, kind: :active_job)
    events = [
      event("attempt_started", 0, delivery_id: "root", job_class: "A"), event("child_enqueued", 1, delivery_id: "child", job_class: "B"),
      event("attempt_started", 2, delivery_id: "child", job_class: "B"), event("attempt_started", 3, delivery_id: "inline", within: "1", job_class: "C"),
      event("attempt_started", 4, delivery_id: "foreign", job_class: "D")
    ]

    expect(JobGuard::Children.list(events, [delivery]).map(&:id)).to eq(%w[child])
    expect(JobGuard::Children.strangers(events, [delivery]).map { |item| item["job_class"] }).to eq(%w[D])
    withdrawn = events + [event("child_withdrawn", 5, delivery_id: "child")]
    expect(JobGuard::Children.list(withdrawn, [delivery])).to be_empty
  end

  it "does not pass when the worker ran a job of someone else" do
    result = JobGuard::ScenarioBuilder.new(:baseline, config: config).job(SlowJob, "own").expect("ran", equals: 1) { FileQueueJob.effects("own") }
    foreign = Thread.new do
      sleep(0.05) while FileQueue.list("ready").empty? && FileQueue.list("running").empty?
      FileQueue::Backend.new.enqueue(EffectJob.new("foreign"))
    end
    answer = result.run
    foreign.join

    expect(answer).to be_inconclusive
    expect(answer.reasons.join).to include("it also ran EffectJob")
  end

  it "counts a job that runs inside another one as part of it" do
    result = JobGuard::ScenarioBuilder.new(:baseline, config: config).job(InlineParentJob, "in").expect("ran", equals: 1) { FileQueueJob.effects("in") }.run
    expect(result).to be_success, result.reasons.inspect
  end

  it "finishes the cleanup when the user presses Ctrl-C again" do
    reader, writer = IO.pipe
    pid = fork do
      $stderr.reopen(File::NULL)
      Signal.trap("INT", "DEFAULT")
      JobGuard::Infrastructure::Uninterrupted.call do
        Process.kill("INT", Process.pid)
        sleep(0.2)
        writer.write("cleaned")
      end
      writer.close
      Process.kill("INT", Process.pid)
      sleep
    end
    writer.close
    _, status = Process.wait2(pid)

    expect(reader.read).to eq("cleaned")
    expect(status.termsig).to eq(Signal.list["INT"])
  end

  it "keeps recording which jobs belong to the run after the journal is full" do
    journal = JobGuard::Infrastructure::EventJournal.create(File.join(workspace, "j.jsonl"), run_id: "r")
    File.write(journal.path, "#{"x" * JobGuard::Infrastructure::EventJournal::MAX_BYTES}\n", mode: "a")
    journal.append("checkpoint_reached", checkpoint: "row")
    journal.append("child_enqueued", delivery_id: "late")

    expect(journal.events.map(&:type)).to eq(%w[child_enqueued])
    expect(journal).not_to be_full
    expect { journal.verify_size! }.to raise_error(JobGuard::JournalLimitError)
  end

  it "refuses to clear a queue after the endpoints changed" do
    result = JobGuard::ScenarioBuilder.new(:baseline, config: config).job(OnceJob, "x").expect("moved", equals: 1) do
      store = Struct.new(:endpoint).new(JobGuard::Infrastructure::Endpoint.new(role: "redis", store: "redis", host: "other", port: 1, name: "0"))
      FileQueueAdapter.cleaned = nil
      FileQueueAdapter.extra_stores = [store]
      1
    end.run

    expect(result).to be_infrastructure_error
    expect(result.reasons.join).to include("settings changed during the run")
    expect(FileQueueAdapter.cleaned).to be_nil
  ensure
    FileQueueAdapter.extra_stores = nil
  end

  describe JobGuard::Redactor do
    it "masks tokens, keys and credentials in their usual shapes" do
      secrets = [
        "github_pat_11ABCDEFG0abcdefghij", "ghu_abcdefghijklmnop1234", "glpat-abcdefghij1234567890", "whsec_abcdefghij1234567890", "xoxe-abcdefghij12345678",
        "-----BEGIN PRIVATE KEY-----\nMIIabcdef\n-----END PRIVATE KEY-----", "https://user:abc/def@example.test/x", 'password="a\\"abcdef"'
      ]
      secrets.each do |secret|
        text = described_class.scrub("see #{secret} here")
        expect(text).to include(described_class::MASK).and(satisfy { |masked| !masked.match?(%r{abcdef|abc/def}) })
      end
    end

    it "survives broken bytes in a secret and slow patterns" do
      with_env("APP_SECRET" => "caf\xE9-secret".b) { expect(described_class.scrub("plain")).to eq("plain") }
      described_class.patterns = [/(a+)+\1$/]
      stub_const("#{described_class}::PATTERN_TIMEOUT", 0.05)
      described_class.patterns = [/^(a+)+(\1)$/]
      expect(described_class.scrub("#{"a" * 60}!")).to eq(described_class::MASK).or(eq("#{"a" * 60}!"))
    ensure
      described_class.patterns = []
    end
  end
end
