require "support/file_queue_adapter"

RSpec.describe "faults, workflows and idempotency" do
  let(:config) do
    build_config(
      adapter: :file_queue, timeout_seconds: 6, settle_seconds: 0.1, recovery_window_seconds: 0.5, teardown_timeout_seconds: 2, shutdown_timeout_seconds: 1
    )
  end

  around do |example|
    FileQueue.directory = File.join(workspace, "queue")
    FileUtils.mkdir_p(FileQueue.directory)
    with_env("FILE_QUEUE_DIR" => FileQueue.directory) { example.run }
  end

  def scenario(id, job, *)
    JobGuard::ScenarioBuilder.new(id, config: config).job(job, *)
  end

  def effects(name = "effect")
    FileQueueJob.effects(name)
  end

  def fired(result)
    result.timeline.select { |event| event["event"] == "fault_triggered" }.map { |event| [event["fault"], event["checkpoint"], event["attempt"]] }
  end

  it "fires several faults, each exactly as often as asked" do
    result = scenario(:fault_injection, EffectJob, "effect").fault(:raise_times, checkpoint: :before_perform, times: 2)
                                                            .fault(:delay, checkpoint: :after_effect, seconds: 0.05)
                                                            .expect("effects", equals: 1) { effects }.run

    expect(result).to be_success, result.reasons.inspect
    expect(fired(result)).to eq([["raise_times", "before_perform", 1], ["raise_times", "before_perform", 2], ["delay", "after_effect", 3]])
  end

  it "does not count a planned fault as injected" do
    result = scenario(:fault_injection, EffectJob, "effect").fault(:raise_once, checkpoint: :before_perform).fault(:raise_once, checkpoint: :nowhere)
                                                            .expect("effects", equals: 1) { effects }.run

    expect(result).to be_inconclusive
    expect(result.reasons.join).to include("fired at nowhere", "never reached")
  end

  it "consumes a fault once across two worker processes" do
    result = scenario(:fault_injection, OnceJob, "effect").fault(:raise_once, checkpoint: :after_effect).deliveries(2, concurrent: true)
                                                          .expect("finished", at_least: 1) { effects }.run

    expect(result).to be_success, result.reasons.inspect
    expect(fired(result).count { |fault, *| fault == "raise_once" }).to eq(1)
    expect(result.attempts).to eq(3)
  end

  it "refuses fault plans that cannot mean anything" do
    builder = scenario(:fault_injection, EffectJob, "x").expect("x", equals: 1) { 1 }
    expect { builder.run }.to raise_error(JobGuard::DefinitionError, /needs a fault/)
    expect { scenario(:fault_injection, EffectJob, "x").fault(:kill_worker, checkpoint: :a) }.to raise_error(JobGuard::DefinitionError)
    expect { scenario(:fault_injection, EffectJob, "x").fault(:raise_times, checkpoint: :a, times: 0) }.to raise_error(JobGuard::DefinitionError)
    expect { scenario(:fault_injection, EffectJob, "x").fault(:delay, checkpoint: :a, seconds: -1) }.to raise_error(JobGuard::DefinitionError)
    expect { scenario(:fault_injection, EffectJob, "x").deliveries(0) }.to raise_error(JobGuard::DefinitionError)
    three = scenario(:fault_injection, EffectJob, "x").deliveries(3, concurrent: true).expect("x", equals: 1) { 1 }
    expect { three.run }.to raise_error(JobGuard::DefinitionError, /exactly 2/)
  end

  it "injects before and after a request the job makes" do
    run = lambda do |checkpoint|
      scenario(:fault_injection, TransactionJob, "SHOP_URL", "key-1").fault(:raise_once, checkpoint: checkpoint).dependency(env: "SHOP_URL", plan: [:ok])
                                                                     .idempotent(:api).run
    end
    before = run.call(:before_request)
    after = run.call(:after_response)

    expect(before.idempotency).to include("attempts" => 2, "requests" => 1, "accepted" => 1, "verdict" => "not_exercised")
    expect(after.idempotency).to include("attempts" => 2, "requests" => 2, "accepted" => 1, "duplicates" => 0, "verdict" => "held")
    expect([before.status, after.status]).to eq(%i[inconclusive passed])
    expect(after.dependencies.first).to include("requests" => 2, "effects" => 1, "distinct_keys" => 1)
  end

  it "does not count a lookup as an effect" do
    run = lambda do |plan, kind = :api, &block|
      scenario(:dependency_failure, LookupJob, "SHOP_URL").dependency(env: "SHOP_URL", plan: plan).idempotent(kind, &block).run
    end
    held = run.call(%i[ok accept_then_drop ok])
    once = run.call([503, :ok, :ok])
    elsewhere = run.call([:ok, 503, :ok]) { |check| check.accepted { 1 } }

    expect(held).to be_success, held.reasons.inspect
    expect(held.idempotency).to include("requests" => 4, "accepted" => 1, "duplicates" => 0, "verdict" => "held")
    expect(held.dependencies.first).to include("requests" => 4, "effects" => 1, "distinct_keys" => 1)
    expect([once, elsewhere].map(&:status)).to eq(%i[inconclusive inconclusive])
    expect(once.idempotency["verdict"]).to eq("not_exercised")
  end

  it "takes the named path for the effect" do
    run = lambda do |path|
      scenario(:dependency_failure, LookupJob, "SHOP_URL").dependency(env: "SHOP_URL", plan: %i[ok accept_then_drop ok])
                                                          .idempotent(:api) { |check| check.path(path) }.run
    end
    expect(run.call("/charges")).to be_success
    expect(run.call("/other").idempotency).to include("accepted" => 0, "verdict" => "missing")
    refuse = ->(&block) { scenario(:duplicate_replay, EffectJob, "x").idempotent(:email, &block).build }
    expect { refuse.call { |check| check.accepted { 1 }.path("/a") } }.to raise_error(JobGuard::DefinitionError, /dependency/)
    expect { refuse.call { |check| check.path("a") } }.to raise_error(JobGuard::DefinitionError, /check.path/)
    expect { refuse.call { |check| check.after(:before_charge) } }.to raise_error(JobGuard::DefinitionError, /before the effect/)
  end

  it "accepts an error that the job handled itself, unless a retry policy gave up" do
    handled = scenario(:baseline, HandlingJob, "h").expect("handled", equals: 1) { effects("handled") }.run
    gave_up = scenario(:baseline, GivingUpJob, "h").expect("handled", equals: 1) { effects("gave up") }.run

    expect(handled).to be_success, handled.reasons.inspect
    expect([handled.job_outcome.to_s, gave_up.job_outcome.to_s]).to eq(%w[completed failed])
    expect(handled.timeline.map { |event| event["event"] }).to include("attempt_failed", "error_handled")
    expect(gave_up).to be_failed
  end

  it "does not pass when recorded events were damaged" do
    result = scenario(:baseline, TornJournalJob, "t").expect("effects", equals: 1) { effects("t") }.run

    expect(result).to be_inconclusive
    expect(result.reasons.join).to include("1 line(s) of the event journal are damaged")
  end

  { before_transaction: 1, before_commit: 1, after_commit: 2 }.each do |checkpoint, rows|
    it "stops a job at #{checkpoint} without instrumentation in the job" do
      result = scenario(:fault_injection, LedgerJob, "entry").fault(:raise_once, checkpoint: checkpoint).expect("rows", equals: rows) { LedgerJob.entries }.run

      expect(result).to be_success, result.reasons.inspect
      expect(fired(result)).to eq([["raise_once", checkpoint.to_s, 1]])
    end
  end

  it "judges duplicates, missing effects, changing keys and unreconciled state" do
    verdict = lambda do |kind = :payment, accepted: 1, keys: nil, state: "paid"|
      scenario(:duplicate_replay, OnceJob, "effect").idempotent(kind) do |check|
        check.accepted { accepted }
        check.keys { keys } if keys
        check.state("paid", equals: "paid") { state }
      end.run
    end

    expect(verdict.call.idempotency).to include("verdict" => "held", "repeated" => true, "reconciled" => true)
    expect(verdict.call(accepted: 2)).to be_failed.and(have_attributes(idempotency: include("verdict" => "duplicated", "duplicates" => 1)))
    expect(verdict.call(accepted: 0)).to be_failed.and(have_attributes(idempotency: include("verdict" => "missing")))
    expect(verdict.call(keys: %w[a b])).to be_failed.and(have_attributes(idempotency: include("verdict" => "changing_keys", "distinct_keys" => 2)))
    expect(verdict.call(keys: ["a", nil])).to be_failed
    expect(verdict.call(keys: %w[a a])).to be_success
    expect(verdict.call(state: "pending")).to be_failed.and(have_attributes(idempotency: include("verdict" => "not_reconciled")))
    expect(verdict.call(accepted: "1")).to be_infrastructure_error
  end

  it "does not call work idempotent that never ran twice" do
    result = scenario(:baseline, EffectJob, "effect").idempotent(:email) { |check| check.accepted { effects } }.run

    expect(result).to be_inconclusive
    expect(result.idempotency["verdict"]).to eq("not_exercised")
    expect(result.reasons.join).to include("repeated")
  end

  it "calls a duplicate or a missing effect a failure even when it cannot tell how often the work ran" do
    run = lambda do |job, count|
      scenario(:retry_after_failure, job, "e").fault(:raise_once, checkpoint: :after_effect).idempotent(:email) { |check| check.accepted(&count) }.run
    end
    twice = run.call(EffectJob, -> { effects("e") })
    never = run.call(OnceJob, -> { 0 })

    expect([twice, never]).to all(be_failed)
    expect([twice, never].map { |result| result.idempotency["verdict"] }).to eq(%w[duplicated missing])
    expect(run.call(OnceJob, -> { 1 })).to be_inconclusive
  end

  it "asks for the checks a kind of effect needs" do
    build = ->(kind, &block) { scenario(:duplicate_replay, EffectJob, "x").idempotent(kind, &block).run }
    expect { build.call(:payment) { |check| check.accepted { 1 } } }.to raise_error(JobGuard::DefinitionError, /check.state/)
    expect { build.call(:email) { |check| check.state(equals: 1) { 1 } } }.to raise_error(JobGuard::DefinitionError, /check.accepted/)
    expect { build.call(:magic) }.to raise_error(JobGuard::DefinitionError, /unknown kind/)
    expect { JobGuard::Idempotency.new(:email, times: 0) }.to raise_error(JobGuard::DefinitionError)
  end

  it "follows child jobs through every queue and finds steps that ran twice" do
    run = lambda do |once|
      builder = scenario(:workflow, FamilyJob, "effect", once).fault(:raise_once, checkpoint: :after_perform)
      builder.workflow do |flow|
        flow.step EffectJob, from: FamilyJob, uses: "log"
        flow.step OnceJob, optional: true
      end
      builder.expect("effects", at_least: 1) { effects }.run
    end
    good = run.call(true)
    bad = run.call(false)

    expect(good).to be_success, good.reasons.inspect
    expect(good.lineage.map { |job| job["job"] }).to eq(%w[FamilyJob EffectJob OnceJob])
    expect(good.workflow["steps"].first).to include("observed" => 1, "outcomes" => { "completed" => 1 })
    expect(bad).to be_failed
    expect(bad.violations).to eq(["EffectJob was enqueued 4 time(s), expected 1"])
    expect(bad.lineage.map { |job| job["queue"] }).to include("elsewhere")
  end

  it "reports missing, unexpected, foreign and wrongly ended steps" do
    run = lambda do |job = FamilyJob, *args, &block|
      scenario(:workflow, job, "raise", *args).workflow(&block).expect("ok", equals: 1) { 1 }.run
    end

    missing = run.call(FamilyJob, true) { |flow| flow.step(EffectJob, times: 2).step(OnceJob).step(DiscardingJob) }
    expect(missing.violations).to contain_exactly("EffectJob was enqueued 1 time(s), expected 2", "DiscardingJob was enqueued 0 time(s), expected 1")
    unexpected = run.call(FamilyJob, true) { |flow| flow.step(EffectJob) }
    expect(unexpected.violations).to eq(["OnceJob was enqueued 1 time(s) but is not part of the workflow"])
    allowed = run.call(FamilyJob, true) { |flow| flow.step(EffectJob).allow_other_jobs }
    expect(allowed).to be_success
    forbidden = run.call(FamilyJob, true) { |flow| flow.forbid(OnceJob).allow_other_jobs }
    expect(forbidden).to be_failed
    outcome = run.call(FamilyJob, true) { |flow| flow.step(EffectJob, outcome: :discarded, from: OnceJob).step(OnceJob) }
    expect(outcome.violations).to contain_exactly(
      "EffectJob ended as completed 1 time(s), expected discarded", "EffectJob was enqueued 1 time(s) by FamilyJob, expected OnceJob"
    )
  end

  it "counts a repeat only when an earlier attempt got as far as the effect" do
    run = lambda do |checkpoint|
      scenario(:fault_injection, EffectJob, "e").fault(:raise_once, checkpoint: checkpoint).idempotent(:email) do |check|
        check.after(:after_effect) if checkpoint == :after_effect
        check.accepted { 1 }
      end.run
    end
    early = run.call(:before_perform)

    expect(early).to be_inconclusive
    expect(early.idempotency).to include("verdict" => "not_exercised", "repeated" => false)
    expect(early.reasons.join).to include("2 attempt(s), 1 of them known to have reached the effect", "after_perform")
    expect(run.call(:after_effect)).to be_success
    thrice = scenario(:duplicate_replay, TripleJob, "t").idempotent(:email, times: 3) { |check| check.accepted { effects("t") } }.run
    expect(thrice).to be_success, thrice.reasons.inspect
  end

  it "does not pass when the job swallowed an injected error" do
    result = scenario(:fault_injection, SwallowingJob, "s").fault(:raise_once, checkpoint: :inside).expect("effects", equals: 1) { effects("s") }.run

    expect(result).to be_inconclusive
    expect(result.reasons.join).to include("swallowed the error at inside")
  end

  def flow(job, *, deliveries: 1, &)
    scenario(:workflow, job, *).workflow(&).deliveries(deliveries).expect("ok", equals: 1) { 1 }.run
  end

  it "follows jobs that another thread enqueued and ignores refused ones" do
    found = flow(ThreadParentJob, "x") { |steps| steps.step OnceJob, from: ThreadParentJob }
    expect(found).to be_success, found.reasons.inspect
    expect(flow(ThreadParentJob, "x") { |steps| steps.forbid OnceJob }).to be_failed

    refused = flow(RefusingParentJob, "x") { |steps| steps.step RefusedJob, optional: true }
    expect(refused).to be_success, refused.reasons.inspect
    expect(refused.workflow["steps"].first["observed"]).to eq(0)
    expect(refused.timeline.map { |event| event["event"] }).to include("child_refused")
  end

  it "judges the order of steps by when the earlier jobs ended" do
    expect(flow(EarlyParentJob, "x") { |steps| steps.step OnceJob, after: EarlyParentJob }.violations.join).to include("while it was still running")
    twice = flow(DedupedParentJob, "x", deliveries: 2) { |steps| steps.step OnceJob, from: DedupedParentJob }
    expect(twice).to be_success, twice.reasons.inspect

    steps = lambda do |list|
      list.step(DiscardingJob, times: 3, outcome: :discarded).step(OnceJob, times: 3, after: DiscardingJob).step(EffectJob, optional: true)
    end
    patient = flow(FanParentJob, "x", true, &steps)
    expect(patient).to be_success, patient.reasons.inspect
    expect(flow(FanParentJob, "x", false, &steps).violations).to eq(["OnceJob started 3 time(s) before DiscardingJob had finished"])
    absent = flow(ThreadParentJob, "x") { |list| list.step(EffectJob, optional: true).step(OnceJob, after: EffectJob) }
    expect(absent).to be_success, absent.reasons.inspect
  end

  it "keeps class names that contain a secret word" do
    result = scenario(:retry_after_failure, Token::RefreshJob, "tok").fault(:raise_once, checkpoint: :before_perform)
                                                                     .expect("effects", equals: 1) { effects("tok") }.run
    document = JSON.parse(JobGuard::Reporters::Json.render([result]))

    expect(document["results"].first["job"]["class"]).to eq("Token::RefreshJob")
    expect(JobGuard::Passport.create(JobGuard::ReportFile.new(document).results).envelope).to be_intact
    expect(JobGuard::Redactor.scrub("token: abc, secret:Abc")).to eq("token: [REDACTED], secret:[REDACTED]")
  end

  it "validates workflow definitions" do
    build = ->(&block) { scenario(:workflow, FamilyJob, "x", true).workflow(&block).expect("x", equals: 1) { 1 }.run }
    broken = {
      /at least one step/ => ->(flow) { flow }, /already part/ => ->(flow) { flow.step(EffectJob).step(EffectJob) },
      /not one of its steps/ => ->(flow) { flow.step(EffectJob, from: OnceJob) }, /wait for each other/ => lambda { |flow|
        flow.step(EffectJob, after: OnceJob).step(OnceJob, after: EffectJob)
      }, /forbidden/ => ->(flow) { flow.step(EffectJob).forbid(EffectJob) }, /named job class/ => ->(flow) { flow.step(Class.new) },
      /times/ => ->(flow) { flow.step(EffectJob, times: 0) }, /can end as/ => ->(flow) { flow.step(EffectJob, outcome: :maybe) },
      /concurrency/ => ->(flow) { flow.concurrency(99) }
    }
    broken.each { |message, block| expect { build.call(&block) }.to raise_error(JobGuard::DefinitionError, message) }
    expect { scenario(:workflow, FamilyJob, "x", true).expect("x", equals: 1) { 1 }.run }.to raise_error(JobGuard::DefinitionError, /needs .workflow/)
  end

  it "follows a retry that moves to another queue" do
    result = scenario(:retry_after_failure, RoutedRetryJob, "effect").fault(:raise_once, checkpoint: :before_perform).expect("effects", equals: 1) do
      effects
    end.run

    expect(result).to be_success, result.reasons.inspect
    expect(result.timeline.find { |event| event["event"] == "retry_routed" }).to include("requested_queue" => "low")
  end

  it "says when children were enqueued but not run" do
    result = scenario(:baseline, FamilyJob, "effect", true).expect("ok", equals: 1) { 1 }.run
    expect(result).to be_success
    expect(result.limitations.join).to include("enqueued 2 other job(s) (EffectJob, OnceJob). They were not run")
  end
end
