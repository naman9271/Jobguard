require "stringio"
require "jobguard/cli"
require "support/file_queue_adapter"

RSpec.describe "unusual input" do
  around do |example|
    FileQueue.directory = File.join(workspace, "queue")
    FileUtils.mkdir_p([FileQueue.directory, File.join(workspace, "spec/jobguard/packs")])
    with_env("FILE_QUEUE_DIR" => FileQueue.directory, "JOBGUARD_ADAPTER" => nil) { example.run }
  end

  before do
    JobGuard.configure do |config|
      config.app_root = workspace
      config.adapter = :file_queue
      config.timeout_seconds = 6
      config.settle_seconds = 0.1
      config.recovery_window_seconds = 0.3
      config.teardown_timeout_seconds = 3
      config.allow_destructive_faults = true
    end
  end

  def refusal(type = JobGuard::DefinitionError)
    yield
    nil
  rescue type => e
    e.message
  end

  def path(name)
    File.join(workspace, name)
  end

  def cli(*)
    @out = StringIO.new
    @err = StringIO.new
    JobGuard::CLI.new(out: @out, err: @err).call([*])
  end

  def event(name, **details)
    { "seq" => 0, "event" => name, "at_ms" => 0, "source" => "worker", "process" => 2 }.merge(details.transform_keys(&:to_s))
  end

  describe "definitions" do
    it "refuses names and blocks that are missing or used twice" do
      expect(refusal { JobGuard.define(" ") { nil } }).to include("needs a name")
      expect(refusal { JobGuard.define("x") }).to include("a block")
      JobGuard.define("x") { build_result }
      expect(refusal { JobGuard.define("x") { nil } }).to include("already defined")
      expect(JobGuard.definitions.first.run).to be_success
      expect(refusal { JobGuard.pack(:payments) }).to include("needs a block")
      expect(refusal { JobGuard.chaos("") { nil } }).to include("needs a name")
      JobGuard.chaos("x") { nil }
      expect(refusal { JobGuard.chaos("x") { nil } }).to include("already defined")
      expect { JobGuard::Adapters.register(:x) }.to raise_error(ArgumentError, /block/)
      expect { build_result(nope: 1) }.to raise_error(ArgumentError, /nope/)
    end

    it "keeps builder options with the scenarios that understand them" do
      build = ->(id = :baseline) { JobGuard.scenario(id).job(EffectJob, "x") }
      expect(refusal { build.call.deliveries(2) }).to include("decides the number")
      expect(refusal { build.call.idempotent(:email).idempotent(:email) }).to include("one kind of effect")
      expect(refusal { build.call.workflow { nil } }).to include("use scenario(:workflow)")
      expect(refusal { build.call(:workflow).workflow }).to include("needs a block")
      expect(refusal { build.call(:dependency_failure).dependency(env: "X_URL", plan: [503], slow_by: 99) }).to include("slow_by")
      faults = build.call(:fault_injection)
      expect(refusal { faults.fault(:raise_once, checkpoint: :a, times: 2) }).to include("times only applies")
      expect(refusal { faults.fault(:raise_once, checkpoint: :a, seconds: 2) }).to include("seconds only applies")
      expect(refusal { faults.fault(:raise_times, checkpoint: :a) }).to include("needs times")
      expect(refusal { faults.fault(:delay, checkpoint: :a) }).to include("needs seconds")
      expect(refusal { faults.fault(:raise_once, checkpoint: :a, job: EffectJob) }).to include("only applies to the workflow")
      expect(refusal { build.call(:workflow).fault(:raise_once, checkpoint: :a, job: "EffectJob") }).to include("named job class")
      together = build.call(:workflow).workflow { |flow| flow.step(OnceJob) }.deliveries(2, concurrent: true).expect("x", equals: 1) { 1 }
      expect(refusal { together.build }).to include("always sequential")
      expect(refusal { build.call.expect("x", equals: 1).build }).to include("block")
    end

    it "refuses transaction scenarios without Active Record" do
      hide_const("ActiveRecord::Base") if defined?(ActiveRecord::Base)
      scenario = JobGuard.scenario(:transaction_commit).job(EffectJob, "x").expect("x", equals: 1) { 1 }
      expect(refusal { scenario.build }).to include("needs Active Record")
    end
  end

  describe "packs" do
    def pack(scenarios, **rest)
      JobGuard::Pack.new({ "name" => "mine", "version" => 1, "summary" => "s", "backends" => ["sidekiq"], "scenarios" => scenarios }.merge(rest))
    end

    def subject_for(job = EffectJob)
      JobGuard::Subject.new.job(job, "x").accepted { 1 }.state("paid", equals: true) { true }
    end

    it "hands every setting of a scenario to the builder" do
      item = { "id" => "a", "scenario" => "fault_injection", "fault" => { "type" => "raise_times", "checkpoint" => "${point}", "times" => 2 },
               "deliveries" => { "count" => 2 }, "dependency" => { "env" => "PAY_URL", "plan" => [503, "ok"] }, "attempts" => 3,
               "outcome" => "failed", "timeout" => 9 }
      interrupt = { "id" => "b", "scenario" => "worker_interrupt", "fault" => { "type" => "terminate_worker", "checkpoint" => "after_effect" },
                    "recovery" => "manual" }
      mine = pack([item, interrupt], "parameters" => { "point" => { "type" => "checkpoint", "default" => "after_effect" } },
                                     "limits" => { "timeout_seconds" => 8 })
      expect(mine.problems).to be_empty
      first = mine.build(item, subject_for).build
      expect(first).to have_attributes(expected_attempts: 3, expected_outcome: :failed, timeout: 8, deliveries: { "count" => 2, "concurrent" => false })
      expect(first.fault).to have_attributes(type: :raise_times, checkpoint: "after_effect", times: 2)
      expect(first.dependency[:plan]).to eq([503, :ok])
      expect(first.probes.map(&:name)).to eq(["accepted effects"])
      expect(mine.build(interrupt, subject_for).build.recovery).to eq(:manual)
      expect(mine.scenario_name(1)).to eq("mine: not a mapping")
    end

    it "passes workflows and transactions on to the scenarios that use them" do
      flow = { "id" => "a", "scenario" => "workflow" }
      commit = { "id" => "b", "scenario" => "transaction_commit" }
      subject = subject_for.workflow { |steps| steps.step(OnceJob) }.transaction { 1 }
      stub_const("ActiveRecord::Base", Class.new) unless defined?(ActiveRecord::Base)
      mine = pack([flow, commit])
      expect(mine.build(flow, subject).build.workflow.steps.map(&:job)).to eq(["OnceJob"])
      expect(mine.build(commit, subject).build.transaction[:body].call).to eq(1)
      expect(refusal { JobGuard::Subject.new.accepted }).to include("needs a block")
      expect(refusal { mine.build(flow, JobGuard::Subject.new) }).to include("name a job")
    end

    it "names badly shaped entries" do
      problems = pack([1, { "id" => "Not good", "scenario" => "baseline" }, { "id" => "c", "scenario" => "retry_exhaustion", "fault" => 1 }],
                      "parameters" => { "x" => 1 }).problems
      expect(problems.join("\n")).to include("parameter x must be a mapping", "scenario 1 must be a mapping", "id must match", "fault must be a mapping")
    end
  end

  describe "commands" do
    let(:report) { save_report(build_result, path("good.json")) }
    let(:bad) { save_report(build_result(:failed), path("bad.json")) }

    it "ask for what is missing" do
      wrong = {
        ["impact", "--report", report] => "needs --dependency", ["bundle", "--report", report, "--output", path("b")] => "every matching scenario passed",
        ["timeline"] => "--report", ["migrate", "assess", "x.rb"] => "--from and --to", ["scenarios", "validate", path("none")] => "not a directory",
        ["scenarios", "validate", path("queue")] => "no .yml files", ["retries", "--job", "not a name", "--app", workspace] => "not a class name",
        ["retries", "--job", "String", "--app", workspace] => "neither an Active Job class", ["retries", "--app", workspace] => "no job class was found"
      }
      wrong.each do |arguments, message|
        expect(cli(*arguments)).to eq(2), arguments.inspect
        expect(@err.string).to include(message)
      end
    end

    it "write the formats they offer" do
      expect(cli("diff", "--baseline", report, "--current", bad, "--format", "html")).to eq(1)
      expect(@out.string).to include("<html", "duplicate effects")
      expect(cli("diff", "--baseline", report, "--current", report)).to eq(0)
      expect(@out.string).to include("No regression was found in the scenarios")
      expect(cli("graph", "--report", report)).to eq(0)
      expect(cli("graph", "--report", report, "--format", "json")).to eq(0)
      expect(JSON.parse(@out.string)).to be_a(Hash)
      expect(cli("timeline", report, "--format", "json")).to eq(0)
      expect(JSON.parse(@out.string)["timelines"].size).to eq(1)
      expect(cli("report", report)).to eq(0)
      expect(cli("scenarios", "list", "--app", workspace, "--format", "json")).to eq(0)
      expect(JSON.parse(@out.string)["packs"].map { |pack| pack["origin"] }.uniq).to eq(["jobguard"])
    end

    it "names two packs with the same name" do
      %w[a b].each { |name| File.write(path("spec/jobguard/packs/#{name}.yml"), File.read(File.join(JobGuard::Pack::BUILT_IN, "email.yml"))) }
      expect(cli("scenarios", "validate", path("spec/jobguard/packs"), "--format", "json")).to eq(2)
      expect(JSON.parse(@out.string)["files"].map { |file| file["problems"] }.uniq).to eq([["the name email is used by another pack"]])
      expect(cli("scenarios", "list", "--app", workspace)).to eq(0)
      expect(@out.string).to include(", local)")
    end

    it "reads retry policies of the jobs in a report" do
      File.write(path("spec/jobguard/config.rb"), "JobGuard.configure { |config| config.app_root = #{workspace.inspect}; config.adapter = :file_queue }\n")
      waits = [event("retry_observed", wait: 1.5), event("retry_routed", requested_queue: "low")]
      result = build_result(adapter: "file_queue", job_class: "EffectJob", timeline: waits, attempts: 2)
      expect(cli("retries", "--app", workspace, "--report", save_report(result, path("r.json")), "--format", "json")).to eq(0)
      expect(JSON.parse(@out.string)["jobs"].first["observed"].first).to include("waits" => [1.5], "queues" => ["low"], "attempts" => 2)
    end

    it "saves a new baseline and keeps diagnostics when asked" do
      File.write(path("spec/jobguard/config.rb"), <<~RUBY)
        JobGuard.configure do |config|
          config.app_root = #{workspace.inspect}
          config.adapter = :file_queue
          config.settle_seconds = 0.1
        end
      RUBY
      File.write(path("spec/jobguard/one.rb"), <<~RUBY)
        JobGuard.define("one") { JobGuard.scenario(:baseline).job(EffectJob, "one").expect("ran", at_least: 1) { FileQueueJob.effects("one") } }
      RUBY
      JobGuard.reset!
      expect(cli("run", "--app", workspace, "--file", path("spec/jobguard/one.rb"), "--diagnostics", "--format", "json", "--output", path("a.json"))).to eq(0)
      expect(Dir[path("tmp/jobguard/runs/*/worker.json")]).not_to be_empty
      JobGuard.reset!
      expect(cli("drift", "--app", workspace, "--baseline", path("a.json"), "--scenario", path("spec/jobguard/one.rb"), "--save", path("b.json"))).to eq(0)
      expect(JobGuard::ReportFile.read(path("b.json")).results.map(&:name)).to eq(["one"])
    end
  end

  describe "evidence" do
    def matrix(*results)
      run = Struct.new(:adapter, :results, :error).new("sidekiq", results.map(&:to_h), nil)
      JobGuard::Matrix.new(Struct.new(:runs).new([run])).behaviours.to_h { |row| [row["name"], row["values"]["sidekiq"]] }
    end

    it "describes behaviour from facts only" do
      scenario = ->(id, **rest) { build_result(name: id + rest.hash.to_s, scenario: id, **rest) }
      rows = matrix(
        scenario.call("retry_after_failure", attempts: 2, facts: { "retry_mechanism" => "active_job" }, timeline: [event("retry_observed", wait: 1.2)]),
        scenario.call("transaction_commit", facts: { "queued_before_transaction_end" => true }),
        scenario.call("transaction_rollback", job_outcome: "not_enqueued"), scenario.call("retry_exhaustion", job_outcome: "discarded", attempts: 3),
        scenario.call("workflow", lineage: [lineage_entry(1, "A"), lineage_entry(2, "B", parent: 1)], workflow: workflow_section({ "B" => [1, 1] })),
        scenario.call("hard_kill")
      )
      expect(rows).to include(
        "automatic retry" => "by active_job, 2 attempts", "delayed execution" => "a retry ran after about 1 s", "discarded job" => "ended as discarded",
        "enqueue before a commit" => "visible before the commit", "enqueue and a rollback" => "nothing was enqueued",
        "followed jobs" => "1 enqueued, all finished", "killed worker" => "unknown, recovery unknown"
      )
      other = matrix(scenario.call("transaction_commit"), scenario.call("transaction_rollback", job_outcome: "completed"),
                     scenario.call("workflow", workflow: workflow_section({}).merge("settled" => false)), scenario.call("retry_after_failure"))
      expect(other).to include("enqueue before a commit" => "hidden until the commit", "enqueue and a rollback" => "the job was completed",
                               "followed jobs" => "0 enqueued, not all finished", "automatic retry" => "by nothing, 1 attempts",
                               "delayed execution" => "not tested")
    end

    it "answers for dependencies only when there was one" do
      build = ->(dependency) { JobGuard::Observations.new(run_id: "r", attempts: [], deliveries: [], job_outcome: nil, dependency: dependency) }
      fixture = JobGuard::Infrastructure::HttpFixture.new(plan: [503])
      expect(%i[accepted_requests accepted_effects distinct_keys request_count].map { |name| build.call(nil).public_send(name) }).to eq([nil] * 4)
      expect(%i[accepted_requests accepted_effects distinct_keys request_count].map { |name| build.call(fixture).public_send(name) }).to eq([0] * 4)
    end

    it "does not trust a check it cannot repeat" do
      odd = JobGuard::Assertions::Assertion.new(name: "x", comparator: "satisfies", expected: nil, actual: 3, passed: true)
      expect(JobGuard::Consistency.problems(build_result(assertions: [odd]))).to be_empty
      below = JobGuard::Assertions::Assertion.new(name: "x", comparator: "at_least", expected: 4, actual: 3, passed: true)
      above = JobGuard::Assertions::Assertion.new(name: "x", comparator: "at_most", expected: 2, actual: 3, passed: true)
      [below, above].each { |item| expect(JobGuard::Consistency.problems(build_result(assertions: [item])).join).to include("marked as passed") }
      expect(JobGuard::Consistency.problems(build_result(definition: nil, fingerprint: nil))).to be_empty
    end

    it "needs all evidence and all checks, not just some" do
      requirement = ->(met) { JobGuard::Evidence::Requirement.new(name: "e#{met}", satisfied: met, detail: nil) }
      part = build_result(requirements: [requirement.call(true), requirement.call(false)])
      expect(JobGuard::Consistency.problems(part).join).to include("says inconclusive")
      mixed = build_result(assertions: [build_assertion(1), build_assertion(2, name: "other")])
      expect(JobGuard::Consistency.problems(mixed).join).to include("says failed")
      [true, nil].each do |value|
        wrong = JobGuard::Assertions::Assertion.new(name: "x", comparator: "equals", expected: 1, actual: value, passed: true)
        expect(JobGuard::Consistency.problems(build_result(assertions: [wrong])).join).to include("marked as passed")
      end
      stranger = build_result(lineage: [lineage_entry(1, "A")], timeline: [event("enqueued", delivery: 2)])
      expect(JobGuard::Consistency.problems(stranger).join).to include("not listed")
    end

    it "weighs every check of a passport" do
      check = ->(name, state) { JobGuard::Passport::Check.new(name: name, state: state, message: "") }
      good = check.call("integrity", :ok)
      cases = {
        check.call("signature", :ok) => [0, "valid and signed"], check.call("signature", :notice) => [0, "nothing shows who made it"],
        check.call("signature", :unchecked) => [3, "NOT checked"], check.call("signature", :failed) => [1, "did not pass"],
        check.call("evidence", :incomplete) => [3, "did not pass"]
      }
      cases.each do |item, (code, text)|
        expect(JobGuard::Passport.exit_code([good, item])).to eq(code)
        expect(JobGuard::Passport.verdict([good, item])).to include(text)
      end
      expect(JobGuard::Passport.summary_of([build_result, build_result(:failed)])).to include("passed" => 1, "failed" => 1, "inconclusive" => 0)
    end

    it "compares reports of versions that recorded less" do
      bare = ->(status) { build_result(status, definition: nil, fingerprint: nil) }
      drift = JobGuard::Drift.new(baseline: [bare.call(:passed)], current: [bare.call(:failed)])
      expect(drift.level(:regression).map(&:kind)).to eq(["duplicate_effects"])
      expect(drift.context).to be_empty
      mixed = JobGuard::Drift.new(baseline: [bare.call(:passed)], current: [build_result])
      expect(mixed.exit_code).to eq(0)
      expect(mixed.to_text).to include("unknown -> ")
      gone = JobGuard::Drift.new(baseline: [build_result], current: [])
      expect(gone.to_text).to include("This is not a pass")
      moved = JobGuard::Drift.new(baseline: [build_result], current: [build_result(violations: ["the job ran 3 times"], status: :failed)])
      expect(moved.level(:regression).map(&:kind)).to include("expectation_violated")
    end

    it "replays what an older report still says" do
      old = build_result(:infrastructure_error, seed: nil, fingerprint: nil)
      replay = JobGuard::Replay.new(old).run([JobGuard::Definition.new(name: old.name, block: nil)]) { build_result(:failed) }
      expect(replay.settings).not_to include(:seed)
      expect(replay.outcome).to eq("different_failure")
      expect(replay.precision).to eq("approximate")
      waiting = JobGuard::Replay.new(build_result(:inconclusive))
      waiting.run([JobGuard::Definition.new(name: old.name, block: nil)]) do
        build_result(:inconclusive, requirements: [JobGuard::Evidence::Requirement.new(name: "other", satisfied: false, detail: nil)])
      end
      expect(waiting.outcome).to eq("inconclusive")
    end

    it "shows passports that are unsigned or damaged" do
      passport = JobGuard::Passport.create([build_result(fingerprint: nil, definition: nil)])
      expect(passport.to_text).to include("not signed", "revisions: not recorded")
      passport.envelope.document["signature"] = "x"
      expect(passport.to_text).to include("damaged signature")
      expect(JobGuard::Passport.verdict(passport.verify(key: OpenSSL::PKey.generate_key("ED25519")))).to include("did not pass every check")
    end

    it "prints results that recorded little" do
      expect(build_result.inspect).to eq('#<JobGuard::Result passed "charge once">')
      failing = JobGuard::Assertions::Assertion.new(name: "rows", comparator: "at_least", expected: 2, actual: 1, passed: false)
      expect(build_result(:failed, assertions: [failing]).reasons.join).to include("at least 2")
      text = JobGuard::Reporters::Text.render([build_result(cleanup_complete: false, status: :infrastructure_error,
                                                            workflow: workflow_section({ "B" => [1, 0, {}] }))])
      expect(text).to include("Cleanup: FAILED", "Step B: 0 of 1\n")
    end
  end

  describe "a project in git" do
    let(:sha) { "ab12" * 10 }

    def revision(head, files = {})
      FileUtils.rm_rf(path(".git"))
      { "HEAD" => head }.merge(files).each do |name, text|
        FileUtils.mkdir_p(File.dirname(path(".git/#{name}")))
        File.write(path(".git/#{name}"), text)
      end
      JobGuard::Fingerprint.revision(workspace)
    end

    it "finds the revision without running git, and never leaves the directory" do
      expect(revision("#{sha}\n")).to eq(sha)
      expect(revision("ref: refs/heads/main\n", "refs/heads/main" => "#{sha}\n")).to eq(sha)
      expect(revision("ref: refs/heads/main\n", "packed-refs" => "# pack\n#{sha} refs/heads/main\n")).to eq(sha)
      expect(revision("ref: refs/heads/main\n", "packed-refs" => "#{sha} refs/heads/other\n")).to be_nil
      expect(revision("ref: refs/heads/main\n")).to be_nil
      expect(revision("ref: refs/../../secret\n")).to be_nil
      expect(revision("nonsense")).to be_nil
      expect(JobGuard::Fingerprint.canonical({ a: [:b, 1] })).to eq('{"a":["b",1]}')
    end
  end

  describe "retry policies" do
    def policy(adapter, **, &)
      stub_const("PolicyJob", Class.new(ActiveJob::Base, &))
      JobGuard::RetryPolicy.new(PolicyJob, adapter: adapter, **)
    end

    it "reads the settings of each backend" do
      stub_const("Sidekiq", Class.new { define_singleton_method(:default_configuration) { { max_retries: 7 } } })
      expect(policy("sidekiq") { nil }.max_attempts).to eq(8)
      off = policy("sidekiq") { define_singleton_method(:get_sidekiq_options) { { "retry" => false, "retry_queue" => "low" } } }
      expect(off.backend).to include("attempts" => 0, "queue" => "low", "source" => "Sidekiq does not retry this job")
      stub_const("GoodJob", Class.new { define_singleton_method(:retry_on_unhandled_error) { true } })
      endless = policy("good_job") { nil }
      expect([endless.max_attempts, endless.findings.map(&:kind)]).to eq(["unlimited", ["unbounded"]])
      stub_const("GoodJob", Class.new { define_singleton_method(:retry_on_unhandled_error) { false } })
      expect(policy("good_job") { nil }.max_attempts).to eq(1)
    end

    it "prints waits, handlers and rules it cannot read" do
      found = policy("solid_queue") do
        retry_on(IOError, wait: :polynomially_longer, attempts: 3) { nil }
        retry_on ArgumentError, wait: ->(count) { count }
        rescue_from KeyError, with: :gone
        define_method(:gone) { |_| nil }
      end
      expect(found.to_text).to include("wait polynomially_longer, then its own block", "wait computed", "rescue_from KeyError with its own code")
    end

    it "compares the declared error with the one that was injected" do
      definition = { "scenario" => "retry_exhaustion", "faults" => [{ "error" => "IOError" }] }
      seen = build_result(scenario: "retry_exhaustion", adapter: "solid_queue", job_class: "PolicyJob", attempts: 5, definition: definition)
      plain = build_result(scenario: "retry_exhaustion", adapter: "solid_queue", job_class: "PolicyJob", attempts: 1, definition: nil, fingerprint: nil)
      found = policy("solid_queue", results: [seen, plain]) { retry_on IOError, attempts: 3 }
      expect(found.findings.select do |item|
        item.basis == "observed"
      end.map(&:detail)).to eq(["3 attempt(s) are declared for IOError, 5 were observed in charge once"])
    end
  end

  describe "chaos" do
    it "stops a worker, slows a dependency and refuses too many combinations" do
      definition = JobGuard::Chaos::Definition.new(name: "c", block: lambda { |experiment|
        experiment.job(EffectJob, "x").checkpoints(:after_effect).dependency(env: "PAY_URL").worker_stops.expect("x", equals: 1) { 1 }
      })
      seen = []
      chaos = JobGuard::Chaos.new(definition, seed: 1, max_scenarios: 60)
      chaos.call do |builder|
        seen << builder.build
        build_result
      end
      expect(seen.map { |spec| spec.scenario.class.id }.uniq).to include(:worker_interrupt, :fault_injection)
      expect(seen.map { |spec| spec.dependency[:plan] }.uniq).to include(%i[slow ok], [503, :ok])
      wide = JobGuard::Chaos::Definition.new(name: "w", block: lambda { |experiment|
        experiment.job(EffectJob, "x").checkpoints(*(1..999).map { |number| "p#{number}" }).dependency(env: "PAY_URL").expect("x", equals: 1) { 1 }
      })
      expect(refusal { JobGuard::Chaos.new(wide, seed: 1).plan }).to include("too many")
    end

    it "does not count a point the job never came back to" do
      definition = JobGuard::Chaos::Definition.new(name: "c", block: ->(experiment) { experiment.job(EffectJob, "x").expect("x", equals: 1) { 1 } })
      open = [JobGuard::Evidence::Requirement.new(name: "raise_times fired at after_perform", satisfied: false, detail: "1 of 2")]
      chaos = JobGuard::Chaos.new(definition, seed: 1, max_scenarios: 60).call do |builder|
        if builder.build.faults.any? do |fault|
          fault.type == :raise_times
        end
          build_result(:inconclusive, requirements: open, facts: { "faults_fired" => 1 })
        else
          build_result
        end
      end
      expect(chaos.exit_code).to eq(0)
      expect(chaos.to_text).to include("N/A", "never came back to this point")
      expect(chaos.to_h["cases"].map { |item| item["status"] }).to include("not_applicable")
    end
  end

  describe "infrastructure" do
    it "answers slowly, drops connections and reports a plan with a success code" do
      fixture = JobGuard::Infrastructure::HttpFixture.new(plan: [:slow, :reset, 201, 302], slow_by: 0.05).tap(&:start)
      ask = -> { Net::HTTP.start("127.0.0.1", URI(fixture.url).port, max_retries: 0) { |http| http.post("/x", "{}") }.code }
      require "net/http"
      expect(ask.call).to eq("200")
      expect { ask.call }.to raise_error(SystemCallError)
      expect([ask.call, ask.call]).to eq(%w[201 302])
      expect(fixture.requests.map(&:action)).to eq(%i[slow reset ok ok])
      expect(fixture.retried_after_failure?).to be(true)
    ensure
      fixture&.stop
    end

    it "names an endpoint it cannot verify" do
      settings = Struct.new(:host, :port, :db, :path)
      cluster = Struct.new(:host, :nodes).new("a", [])
      stub_const("Sidekiq", Struct.new(:config) { def redis = yield(self) }.new(cluster))
      expect(refusal(JobGuard::UnsafeEndpointError) { JobGuard::Infrastructure::RedisStore.new }).to include("Sentinel or Cluster")
      Sidekiq.config = settings.new("redis", 6379, 2, nil)
      expect(JobGuard::Infrastructure::RedisStore.new.endpoint).to have_attributes(host: "redis", port: 6379, name: "2")
      Sidekiq.config = settings.new(nil, nil, 0, "/run/redis.sock")
      expect(JobGuard::Infrastructure::RedisStore.new.endpoint).to have_attributes(host: "localhost", port: 0)
    end

    it "refuses commands that are not a list of strings" do
      supervisor = JobGuard::Infrastructure::WorkerSupervisor.new
      [[], "sh -c x", ["sh", 1], ["sh\0"]].each do |argv|
        expect(refusal(JobGuard::WorkerBootError) { supervisor.start(id: "1", argv: argv, env: {}, chdir: workspace) }).to include("argument vector")
      end
      expect(refusal(JobGuard::WorkerBootError) { supervisor.start(id: "1", argv: [path("none")], env: {}, chdir: workspace) }).to include("ENOENT")
      expect(supervisor.workers).to be_empty
    end

    it "reads a journal that was cut or replaced" do
      journal = JobGuard::Infrastructure::EventJournal.create(path("events.jsonl"), run_id: "r")
      2.times { journal.append("enqueued", delivery_id: "d") }
      expect(journal.events.size).to eq(2)
      first = File.readlines(journal.path).first
      File.write(journal.path, first)
      expect(journal.events.size).to eq(1)
      File.write(journal.path, first + first.chomp[0, 20])
      expect(journal.events.size).to eq(1)
      expect(journal.damaged).to eq(0)
    end

    it "explains how a worker ended" do
      adapter = FileQueueAdapter.new
      reason = ->(status) { adapter.send(:exit_reason, Struct.new(:status).new(status)) }
      system("kill -TERM $$")
      expect(reason.call(Process.last_status)).to eq("signal 15")
      system("exit 3")
      expect(reason.call(Process.last_status)).to eq("exit status 3")
      expect(reason.call(:unknown)).to eq("status unknown")
      expect(refusal(JobGuard::PreflightError) { adapter.send(:verify_minimum!, "x", "1.0", "2.0") }).to include("older than 2.0")
      expect { adapter.stop_worker!(nil, nil, mode: :other, deadline: nil) }.to raise_error(ArgumentError)
    end
  end

  it "asks a base adapter for every part it needs" do
    base = JobGuard::Adapters::Base.new
    {
      name: [], capabilities: [], verify_installed!: [], verify_backend_mode!: [nil], verify_target!: [nil], queue_store: []
    }.each { |name, arguments| expect { base.public_send(name, *arguments) }.to raise_error(NotImplementedError) }
    expect(base.requires_store?).to be(true)
  end

  it "lets a direct replay fail where the job fails" do
    direct = JobGuard::Adapters.fetch(:direct)
    expect(refusal(JobGuard::UnsupportedError) { direct.verify_target!(Struct.new(:kind).new(:sidekiq_job)) }).to include("only runs Active Job")
    JobGuard.configure do |config|
      config.app_root = workspace
      config.execution_mode = :direct_replay
    end
    result = JobGuard.scenario(:baseline).job(BrokenJob, "raise-x").expect("effects", equals: 1) { FileQueueJob.effects("raise-x") }.run
    expect(result).to be_failed, result.reasons.inspect
    expect(result.job_outcome.to_s).to eq("failed")
  end
end
