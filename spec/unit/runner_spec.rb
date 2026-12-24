require "support/file_queue_adapter"
require "rspec/expectations"
require "json_schemer"

RSpec.describe JobGuard::Runner do
  let(:config) do
    build_config(
      adapter: :file_queue, timeout_seconds: 6, settle_seconds: 0.1, recovery_window_seconds: 0.5, teardown_timeout_seconds: 2,
      shutdown_timeout_seconds: 1, allow_destructive_faults: true
    )
  end

  around do |example|
    FileQueue.directory = File.join(workspace, "queue")
    FileUtils.mkdir_p(FileQueue.directory)
    with_env("FILE_QUEUE_DIR" => FileQueue.directory) { example.run }
  end

  def scenario(id, job, name = "effect", settings: config)
    JobGuard::ScenarioBuilder.new(id, config: settings).job(job, name)
  end

  def effects(count, name = "effect")
    ["effects", { equals: count }, proc { FileQueueJob.effects(name) }]
  end

  def run(builder, count = 1)
    name, comparison, block = effects(count)
    builder.expect(name, **comparison, &block).run
  end

  def workers_left
    JobGuard::Infrastructure::ProcessTable.with_environment("FILE_QUEUE_DIR", FileQueue.directory) - [Process.pid]
  end

  after { expect(workers_left).to be_empty }

  it "passes a baseline run and leaves only the report behind" do
    result = run(scenario(:baseline, EffectJob))

    expect(result).to be_success
    expect(result).to have_attributes(job_outcome: :completed, mode: "real_worker", attempts: 1, deliveries: 1, cleanup_complete: true)
    expect(result.timeline.map { |event| event["event"] }).to include(
      "worker_ready", "enqueued", "attempt_started", "attempt_finished", "worker_stopped", "cleanup_completed"
    )
    expect(Dir.children(File.join(config.artifacts_path, "runs"))).to be_empty
    expect(JSON.parse(File.read(result.report_path))).to eq(JSON.parse(JSON.generate(result.to_h)))
  end

  it "separates safe from unsafe jobs with the same assertion" do
    expect(run(scenario(:duplicate_replay, OnceJob, "effect"))).to be_success
    File.delete(File.join(FileQueue.directory, "effects.log"))
    unsafe = run(scenario(:duplicate_replay, EffectJob, "effect"))

    expect(unsafe).to be_failed
    expect(unsafe).to have_attributes(deliveries: 2, attempts: 2)
    expect(unsafe.reasons).to eq(["effects: expected 1, observed 2"])
  end

  it "replays the same input even when a block builds the arguments" do
    counter = 0
    builder = JobGuard::ScenarioBuilder.new(:duplicate_replay, config: config).job(EffectJob) { ["effect-#{counter += 1}"] }
    builder.expect("effects", equals: 1) { FileQueueJob.effects("effect-1") }

    expect(builder.run).to be_failed
    expect(builder.run.assertions.first.actual).to eq(2)
    expect(counter).to eq(2)
  end

  it "stops a run whose journal grows without limit" do
    stub_const("JobGuard::Infrastructure::EventJournal::MAX_BYTES", 300)
    result = run(scenario(:baseline, EffectJob))

    expect(result).to be_infrastructure_error
    expect(result.reasons.join).to include("too many events")
    expect(result.cleanup_complete).to be(true)
  end

  it "proves a native retry" do
    result = run(scenario(:retry_after_failure, EffectJob).fault(:raise_once, checkpoint: :after_effect), 2)

    expect(result).to be_success
    expect(result).to have_attributes(deliveries: 1, attempts: 2)
    expect(result.facts["retry_mechanism"]).to eq("active_job")
  end

  it "reports a job without retries as unsupported" do
    result = run(scenario(:retry_after_failure, BrokenJob).fault(:raise_once, checkpoint: :after_effect))

    expect(result).to be_unsupported
    expect(result.reasons.first).to include("no automatic retry")
  end

  it "is inconclusive when the checkpoint is never reached" do
    result = run(scenario(:retry_after_failure, EffectJob).fault(:raise_once, checkpoint: :elsewhere))

    expect(result).to be_inconclusive
    expect(result.reasons).to include(/fault fired at elsewhere/)
  end

  it "is inconclusive when the job hides the injected error" do
    result = run(scenario(:retry_after_failure, SwallowingJob).fault(:raise_once, checkpoint: :inside))

    expect(result).to be_inconclusive
    expect(result.reasons.join).to include("swallowed")
  end

  it "counts attempts until the retry policy gives up" do
    exhausted = scenario(:retry_exhaustion, EffectJob).fault(:raise_always, checkpoint: :before_perform)
    expect(run(exhausted.expect_attempts(3), 0)).to be_success

    wrong = scenario(:retry_exhaustion, EffectJob).fault(:raise_always, checkpoint: :before_perform).expect_attempts(2)
    expect(run(wrong, 0).reasons).to eq(["delivery 1 was attempted 3 time(s), expected 2"])
  end

  it "does not call a single failure an exhausted retry policy" do
    single = -> { scenario(:retry_exhaustion, BrokenJob).fault(:raise_always, checkpoint: :before_perform) }

    expect(run(single.call, 0)).to be_unsupported
    expect(run(single.call.expect_attempts(1), 0)).to be_success
  end

  it "does not count the faulted attempt as its own retry" do
    result = run(scenario(:retry_after_failure, BrokenJob, "raise").fault(:raise_once, checkpoint: :before_perform, attempt: 2))
    expect(result).to be_inconclusive

    last = scenario(:retry_after_failure, ChainedJob).fault(:raise_once, checkpoint: :after_perform, attempt: 2).expect_outcome(:failed)
    expect(run(last)).to be_unsupported
  end

  it "stops when the worker cannot load the requested error" do
    stub_const("OnlyHereError", Class.new(StandardError))
    result = run(scenario(:retry_after_failure, EffectJob).fault(:raise_once, checkpoint: :after_effect, error: OnlyHereError), 2)

    expect(result).to be_infrastructure_error
    expect(result.reasons.first).to include("the worker does not know OnlyHereError")
  end

  it "counts every attempt even when the timeline is cut short" do
    result = run(scenario(:retry_after_failure, ChattyJob).fault(:raise_once, checkpoint: :last_row))

    expect(result).to be_success
    expect(result.attempts).to eq(2)
    expect(result.timeline.size).to eq(200)
    expect(result.timeline_notes.join).to include("shows 200 of").and include("checkpoint_reached")
    expect(result.timeline.map { |event| event["event"] }).to include("fault_triggered", "retry_observed", "cleanup_completed")
  end

  it "proves overlap or stays inconclusive" do
    met = run(scenario(:concurrent_replay, EffectJob), 2)
    expect(met).to be_success
    expect(met.facts).to include("overlapping_attempts" => 2, "overlapping_processes" => 2)

    kept_apart = scenario(:concurrent_replay, LockedJob, "locked").fault(:barrier, checkpoint: :inside_lock).timeout(3)
    result = kept_apart.expect("effects", equals: 2) { FileQueueJob.effects("locked") }.run
    expect(result).to be_inconclusive
    expect(result.reasons.join).to include("never met")
  end

  it "resumes after a graceful stop" do
    result = run(scenario(:worker_interrupt, OnceJob).fault(:terminate_worker, checkpoint: :after_effect))

    expect(result).to be_success
    expect(result).to have_attributes(mode: "recovery_experiment", attempts: 2)
    expect(result.facts["recovery"]).to eq("automatic")
  end

  it "lets a draining worker finish its job" do
    result = run(scenario(:worker_interrupt, EffectJob).fault(:terminate_worker, checkpoint: :after_effect, drain: true))

    expect(result).to be_success
    expect(result.attempts).to eq(1)
  end

  it "reports a killed job without an outcome as inconclusive" do
    result = run(scenario(:hard_kill, OnceJob).fault(:kill_worker, checkpoint: :after_effect).timeout(2))

    expect(result).to be_inconclusive
    expect(result.job_outcome).to eq(:unresolved)
  end

  it "reports job loss loudly and separates it from the invariant" do
    with_env("FILE_QUEUE_LOSES_JOBS" => "1") do
      observed = run(scenario(:hard_kill, OnceJob).fault(:kill_worker, checkpoint: :after_effect))
      expect(observed).to have_attributes(status: :passed, job_outcome: :lost)
      expect(observed.limitations.join).to include("The backend lost this job")

      strict = run(scenario(:hard_kill, OnceJob).fault(:kill_worker, checkpoint: :after_effect).expect_outcome(:completed))
      expect(strict).to be_failed

      manual = run(scenario(:hard_kill, OnceJob).fault(:kill_worker, checkpoint: :after_effect).recovery(:manual).expect_outcome(:completed))
      expect(manual).to be_success
      expect(manual.facts["recovery"]).to eq("manual: manual_reenqueue")
      expect(manual.deliveries).to eq(2)
    end
  end

  it "notices a job lost by a graceful stop" do
    result = with_env("FILE_QUEUE_LOSES_JOBS" => "1", "FILE_QUEUE_ABANDONS" => "1") do
      run(scenario(:worker_interrupt, OnceJob).fault(:terminate_worker, checkpoint: :after_effect))
    end

    expect(result).to have_attributes(status: :failed, job_outcome: :lost)
  end

  it "refuses interruptions that were not allowed" do
    careful = config.with(allow_destructive_faults: false)
    result = run(scenario(:hard_kill, OnceJob, settings: careful).fault(:kill_worker, checkpoint: :after_effect))

    expect(result).to be_unsupported
    expect(result.attempts).to eq(0)
  end

  it "reports unsupported scenarios before starting anything" do
    stub_const("ActiveRecord::Base", Class.new { def self.connection_handler = Struct.new(:x) { def connection_pool_list(*) = [] }.new })
    allow(JobGuard::Infrastructure::Databases).to receive(:in_use).and_return([])
    result = run(scenario(:transaction_commit, EffectJob).optional)

    expect(result).to be_unsupported
    expect(result).to be_skipped
    expect(result.exit_code).to eq(0)
    expect(result.reasons.first).to include("files know nothing about transactions")
  end

  it "counts requests and effects of a failing dependency" do
    result = scenario(:dependency_failure, HttpJob, "key-1").dependency(env: "DEPENDENCY_URL", plan: [500, :accept_then_drop, :ok])
                                                            .expect("effects", equals: 1, &:accepted_effects)
                                                            .expect("requests", equals: 3, &:request_count).run

    expect(result).to be_success
    expect(result.facts).to include("accepted_requests" => 2)
    expect(result.to_h.to_s).not_to include("key-1", "token=secret")
  end

  it "does not accept a swallowed failure as a retry" do
    result = scenario(:dependency_failure, ImpatientHttpJob, "key-1").dependency(env: "DEPENDENCY_URL", plan: [:ok, 503])
                                                                     .expect("effects", equals: 1, &:accepted_effects).run

    expect(result).to be_inconclusive
    expect(result.reasons.join).to include("the last failed request was not repeated")
  end

  it "fails when the job itself fails, without leaking its message" do
    result = run(scenario(:baseline, BrokenJob, "raise"), 0)

    expect(result).to be_failed
    expect(result.job_outcome).to eq(:failed)
    expect(result.to_h.to_s).not_to include("secret customer data")
  end

  it "tells discarded jobs from failed ones" do
    expect(run(scenario(:baseline, DiscardingJob), 0)).to have_attributes(status: :failed, job_outcome: :discarded)
    expect(run(scenario(:baseline, DiscardingJob).expect_outcome(:discarded), 0)).to be_success
  end

  it "is inconclusive when the job never finishes" do
    result = run(scenario(:baseline, HangingJob).timeout(1), 0)

    expect(result).to be_inconclusive
    expect(result.assertions.first).to be_passed
  end

  it "bounds an enqueue that never returns" do
    builder = JobGuard::ScenarioBuilder.new(:baseline, config: config).job(EffectJob) { sleep }.timeout(0.5)
    result = run(builder, 0)

    expect(result).to be_inconclusive
    expect(result.reasons.first).to include("exceeded its 0.5s deadline")
  end

  it "keeps a result when a probe raises something that is not a StandardError" do
    [-> { require "no/such/file" }, -> { raise RSpec::Expectations::ExpectationNotMetError, "nope" }].each do |probe|
      result = scenario(:baseline, EffectJob).expect("broken", equals: 1) { probe.call }.run

      expect(result).to be_infrastructure_error
      expect(result.errors.first["category"]).to eq("probe")
    end
  end

  it "classifies a broken probe as infrastructure" do
    result = scenario(:baseline, EffectJob).expect("broken", equals: 1) { raise "boom" }.run

    expect(result).to be_infrastructure_error
    expect(result.errors.first["category"]).to eq("probe")
  end

  it "reports boot crashes and boot timeouts as infrastructure errors" do
    with_env("FILE_QUEUE_BOOT" => "crash") do
      expect(run(scenario(:baseline, EffectJob)).reasons.first).to include("exited during boot (exit status 7)")
    end
    with_env("FILE_QUEUE_BOOT" => "hang") do
      result = run(scenario(:baseline, EffectJob, settings: config.with(boot_timeout_seconds: 1, teardown_timeout_seconds: 1)))
      expect(result).to be_infrastructure_error
      expect(result.reasons.first).to include("did not report ready")
    end
  end

  it "never lets a passing invariant hide a cleanup failure" do
    result = with_env("FILE_QUEUE_BREAK_CLEANUP" => "1") { run(scenario(:baseline, EffectJob)) }

    expect(result).to be_infrastructure_error
    expect(result.assertions).to all(be_passed)
    expect(result.cleanup_complete).to be(false)
    expect(result.errors.first["category"]).to eq("cleanup")

    require "jobguard/cleanup"
    allow(JobGuard::Infrastructure::ProcessTable).to receive(:running?).and_return(false)
    expect(JobGuard::Cleanup.new(config).call.map(&:action)).to eq([:cleaned])
    expect(FileQueueAdapter.cleaned.size).to eq(1)
  end

  it "removes stubborn workers and their children" do
    stubborn = config.with(teardown_timeout_seconds: 1)
    result = with_env("FILE_QUEUE_IGNORE_TERM" => "1", "FILE_QUEUE_CHILD" => "1") { run(scenario(:baseline, EffectJob, settings: stubborn)) }

    expect(result).to be_success
  end

  it "tears down workers when the runner is interrupted" do
    builder = scenario(:baseline, EffectJob).expect("interrupt", equals: 1) { raise Interrupt }

    expect { builder.run }.to raise_error(Interrupt)
    expect(Dir.children(File.join(config.artifacts_path, "runs"))).to be_empty
  end

  it "refuses test and inline adapters" do
    EffectJob.queue_adapter = :inline
    result = run(scenario(:baseline, EffectJob))

    expect(result).to be_infrastructure_error
    expect(result.reasons.first).to include("InlineAdapter, not the file queue")
    expect(FileQueueJob.effects("effect")).to eq(0)
  ensure
    EffectJob.queue_adapter = FileQueue::Backend.new
  end

  %w[production staging].each do |name|
    it "touches nothing in #{name}" do
      result = with_env("RAILS_ENV" => name) { run(scenario(:baseline, EffectJob)) }

      expect(result).to be_infrastructure_error
      expect(File).not_to exist(config.artifacts_path)
      expect(FileQueue.list("ready")).to be_empty
    end
  end

  it "reports an unwritable report as an infrastructure error" do
    allow(JobGuard::Infrastructure::AtomicFile).to receive(:write).and_wrap_original do |original, path, content|
      raise Errno::ENOSPC if File.dirname(path) == config.artifacts_path

      original.call(path, content)
    end
    result = run(scenario(:baseline, EffectJob))

    expect(result).to be_infrastructure_error
    expect(result.report_path).to be_nil
  end

  it "replays directly without claiming a real worker" do
    direct = config.with(execution_mode: :direct_replay)
    expect(run(scenario(:duplicate_replay, OnceJob, settings: direct))).to have_attributes(status: :passed, mode: "direct_replay", attempts: 2)
    expect(run(scenario(:retry_after_failure, OnceJob, settings: direct).fault(:raise_once, checkpoint: :after_effect))).to be_unsupported
    expect(run(scenario(:baseline, BrokenJob, "raise", settings: direct), 0)).to have_attributes(status: :failed, job_outcome: :failed)
  end

  it "keeps two runs in the same project apart" do
    first, second = %w[one two].map do |name|
      Thread.new { scenario(:baseline, EffectJob, name, settings: config).expect("effects", equals: 1) { FileQueueJob.effects(name) }.run }
    end.map(&:value)

    expect(first.run_id).not_to eq(second.run_id)
  end

  it "matches the published schema for every status" do
    registry = ->(uri) { JSON.parse(File.read(File.expand_path("../../schemas/#{File.basename(uri.path)}", __dir__))) }
    schema = JSONSchemer.schema(registry.call(URI("x:/report-v1.json")), ref_resolver: registry, format: true)
    results = [
      run(scenario(:baseline, EffectJob)), run(scenario(:baseline, EffectJob), 9),
      run(scenario(:retry_after_failure, BrokenJob).fault(:raise_once, checkpoint: :after_effect), 3),
      run(scenario(:retry_after_failure, EffectJob).fault(:raise_once, checkpoint: :elsewhere)),
      scenario(:baseline, EffectJob).expect("broken", equals: 1) { raise "boom" }.run,
      with_env("RAILS_ENV" => "production") { run(scenario(:baseline, EffectJob)) }
    ]

    expect(results.map(&:status).uniq).to match_array(JobGuard::Status::ALL)
    document = JSON.parse(JobGuard::Reporters::Json.render(results))
    expect(schema.validate(document).map { |error| error["error"] }).to be_empty
    expect(document["exit_code"]).to eq(2)
  end
end
