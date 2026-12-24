require "json_schemer"
require "support/demo"

RSpec.describe "reliability tools on real workers" do
  after { expect(Demo.leftovers).to eq(Demo::CLEAN) }

  def output(name)
    File.join(@directory ||= Dir.mktmpdir("jobguard-advanced"), name)
  end

  after { FileUtils.remove_entry(@directory) if @directory }

  def schema_errors(report)
    registry = ->(uri) { JSON.parse(File.read(File.expand_path("../../schemas/#{File.basename(uri.path)}", __dir__))) }
    JSONSchemer.schema(registry.call(URI("x:/report-v1.json")), ref_resolver: registry, format: true).validate(report).map { |error| error["error"] }
  end

  attempts_after_exhaustion = { "sidekiq" => 4, "solid_queue" => 2, "good_job" => 2 }

  %w[sidekiq solid_queue good_job].each do |adapter|
    describe adapter do
      it "follows a workflow through retries, discards and compensation" do
        outcome = Demo.run("workflow_scenarios", adapter: adapter)

        expect(outcome.statuses).to eq(
          "careful fulfilment runs every step once after a retry" => "passed", "careless fulfilment runs every step once after a retry" => "failed",
          "a packing step that fails once does not ship twice" => "passed", "an undeliverable order is refunded" => "passed"
        ), outcome.report["results"].map { |item| item["violations"] }.inspect
        careless = outcome.result("careless fulfilment runs every step once after a retry")
        expect(careless["violations"]).to eq(["PackItemJob was enqueued 6 time(s), expected 3"])
        refund = outcome.result("an undeliverable order is refunded")
        expect(refund["lineage"].map { |job| [job["job"], job["outcome"]] }).to include(%w[ShipOrderJob discarded], %w[RefundOrderJob completed])
        expect(schema_errors(outcome.report)).to be_empty
      end

      it "follows only the jobs that were really enqueued, from any thread" do
        outcome = Demo.run("edge_scenarios", adapter: adapter)
        extra = { "sidekiq" => ["native jobs are followed through every way to enqueue them"], "good_job" => ["the callback of a batch is followed"] }

        expect(outcome.statuses).to eq({
          "enqueues that were rolled back do not count" => "passed", "a job enqueued by another thread is followed" => "passed",
          "a job enqueued by another thread cannot hide" => "failed"
        }.merge(extra.fetch(adapter, []).to_h { |name| [name, "passed"] })), outcome.report["results"].map { |item| item["violations"] }.inspect
        expect(schema_errors(outcome.report)).to be_empty
      end

      it "injects faults around transactions and requests and judges idempotency" do
        outcome = Demo.run("fault_scenarios", adapter: adapter)

        expect(outcome.statuses.values).to eq(%w[passed passed failed passed]), outcome.statuses.inspect
        random = outcome.result("a random key after the gateway accepted the charge")
        expect(random["idempotency"]).to include("verdict" => "duplicated", "accepted" => 2, "requests" => 2, "attempts" => 2)
        commits = outcome.result("payment survives a failure before every commit")["timeline"]
        expect(commits.select { |event| event["event"] == "fault_triggered" }.map { |event| event["checkpoint"] }).to include("before_commit", "after_charge")
        expect(schema_errors(outcome.report)).to be_empty
      end

      it "follows retries to another queue and counts nested ones" do
        outcome = Demo.run("retry_scenarios", adapter: adapter)
        native = adapter == "sidekiq" ? "passed" : "unsupported"

        expect(outcome.statuses).to include("LowPriorityRetryJob is retried on another queue" => "passed",
                                            "SidekiqRetryQueueJob is retried on another queue" => native)
        expect(outcome.result("retry_on and backend retries add up").dig("evidence", "attempts_observed")).to eq(attempts_after_exhaustion.fetch(adapter))
        policy = JSON.parse(Demo.jobguard("retries", "--adapter", adapter, "--job", "DoubledRetryJob", "--format", "json").out)
        expect(policy["jobs"].first["max_attempts"]).to eq(attempts_after_exhaustion.fetch(adapter))
      end

      it "runs the payments pack against a safe and an unsafe job" do
        safe = Demo.run("pack_scenarios", adapter: adapter)
        unsafe = Demo.run("pack_scenarios", adapter: adapter, env: { "DEMO_UNSAFE" => "1" })

        expect(safe.statuses.values).to eq(["passed"] * 4)
        expect(unsafe.statuses.values.count("failed")).to eq(3), unsafe.statuses.inspect
        expect(unsafe.statuses["payments: a failure before the job starts is retried"]).to eq("passed")
      end

      it "runs the packs for other services against stable and random keys" do
        safe = Demo.run("service_pack_scenarios", adapter: adapter)
        unsafe = Demo.run("service_pack_scenarios", adapter: adapter, env: { "DEMO_UNSAFE" => "1" })

        expect(safe.statuses.values).to eq(["passed"] * 6), safe.report["results"].map { |item| item["requirements"] }.inspect
        lost = unsafe.statuses.select { |name, _| name.include?("answer got lost") }
        expect(lost.values).to eq(%w[failed failed])
        expect(unsafe.statuses.except(*lost.keys).values).to eq(["passed"] * 4)
      end

      it "takes neither lookups, handled errors nor early failures for something else" do
        outcome = Demo.run("evidence_scenarios", adapter: adapter)
        native = { "a job ID in the arguments of another job" => "passed", "an iterable job that was interrupted did not fail" => "passed" }

        expect(outcome.statuses).to eq({
          "a lookup before the charge is not a second charge" => "passed", "a careless job stopped at after_lookup" => "inconclusive",
          "a careless job stopped at after_charge" => "failed", "a job that handles its own error has completed" => "passed"
        }.merge(adapter == "sidekiq" ? native : {})), outcome.report["results"].map { |item| item.values_at("violations", "assertions") }.inspect
        expect(schema_errors(outcome.report)).to be_empty
      end

      it "finds the smallest failing chaos case and none for a careful job" do
        arguments = ["chaos", "spec/jobguard/chaos_experiments.rb", "--adapter", adapter, "--seed", "42", "--format", "json"]
        careless, careful = [%w[careless 8], %w[careful 5]].map do |only, cases|
          Thread.new { Demo.jobguard(*arguments, "--only", only, "--max-scenarios", cases, "--max-failures", "1") }
        end.map(&:value)
        failed = JSON.parse(careless.out)["experiments"].first["cases"].last

        expect([careless.exit_code, careful.exit_code]).to eq([1, 0])
        expect(failed).to include("status" => "failed", "confirmed" => true)
        expect(failed["minimal"]["settings"].values.count { |value| !%w[none ok once].include?(value) }).to eq(1)
        expect(JSON.parse(careful.out)["experiments"].first["cases"].map { |item| item["status"] }).to eq(["passed"] * 5)
      end

      it "replays a failure and catches the regression through drift" do
        retry_case = ["--only", "retry after", "--format", "json"]
        good, bad = %w[safe unsafe].map { |kind| output("#{kind}.json") }
        { good => "safe_scenarios", bad => "unsafe_scenarios" }.each do |path, file|
          Demo.jobguard("run", "--adapter", adapter, "--file", "spec/jobguard/#{file}.rb", *retry_case, "--output", path)
        end
        Demo.jobguard("bundle", "--report", bad, "--output", output("bundles"))
        replay = Demo.jobguard("replay", Dir[output("bundles/*.json")].first, "--format", "json")
        drift = Demo.jobguard("drift", "--adapter", adapter, "--baseline", good, "--scenario", "spec/jobguard/unsafe_scenarios.rb", *retry_case)

        expect(JSON.parse(replay.out)).to include("outcome" => "reproduced", "precision" => "same configuration")
        expect(drift.exit_code).to eq(1)
        expect(JSON.parse(drift.out)["changes"].map { |item| item["kind"] }).to include("duplicate_effects")
      end
    end
  end

  describe "SQLite" do
    let(:sqlite) { { "DEMO_DATABASE" => "sqlite" } }

    before(:context) do
      out, err, status = Demo.capture("bin/setup", env: { "DEMO_DATABASE" => "sqlite" })
      raise "#{out}\n#{err}" unless status.success?
    end

    %w[sidekiq solid_queue].each do |adapter|
      it "tells safe from unsafe jobs with #{adapter}" do
        safe = Demo.run("safe_scenarios", adapter: adapter, env: sqlite)
        unsafe = Demo.run("unsafe_scenarios", adapter: adapter, env: sqlite)

        expect(safe.statuses.values).to eq(["passed"] * 12), safe.statuses.inspect
        expect(unsafe.statuses.values).to eq(["failed"] * 5), unsafe.statuses.inspect
      end
    end

    it "refuses a database file that was never claimed" do
      path = File.join(Demo::ROOT, "storage/test_provider.sqlite3")
      FileUtils.mv(path, "#{path}.claimed")
      File.write(path, "")
      outcome = Demo.run("safe_scenarios", adapter: "solid_queue", env: sqlite, arguments: ["--only", "baseline"])

      expect(outcome.exit_code).to eq(2)
      expect(outcome.report["results"].first["errors"].first["message"]).to include("no JobGuard ownership marker")
    ensure
      FileUtils.mv("#{path}.claimed", path)
    end
  end

  it "shows how three backends treat a killed worker" do
    html = output("matrix.html")
    arguments = ["matrix", "spec/jobguard/safe_scenarios.rb", "--adapters", "sidekiq,solid_queue,good_job", "--only", "killed import"]
    json = Demo.jobguard(*arguments, "--format", "json")
    row = JSON.parse(json.out)["behaviours"].find { |item| item["name"] == "killed worker" }

    expect(json.exit_code).to eq(0)
    expect(row["values"]).to eq(
      "sidekiq" => "lost, recovery none", "solid_queue" => "failed, recovery none", "good_job" => "completed, recovery automatic"
    )
    expect(Demo.jobguard("matrix", "spec/jobguard/safe_scenarios.rb", "--adapters", "sidekiq,good_job", "--only", "baseline", "--format", "html",
                         "--output", html).exit_code).to eq(0)
    expect(File.read(html)).to include("Backends side by side").and(satisfy { |text| !text.match?(/<script|src=|https?:/) })
  end

  it "assesses a move from Sidekiq without calling it proven" do
    outcome = Demo.jobguard("migrate", "assess", "spec/jobguard/retry_scenarios.rb", "--from", "sidekiq", "--to", "good_job", "--format", "json")
    document = JSON.parse(outcome.out)

    expect(outcome.exit_code).to eq(3)
    expect(document["configuration"]).to include("DoubledRetryJob: up to 4 attempts on sidekiq, 2 on good_job")
    expect(document["remaining"].join).to include("transaction_rollback was not decided", "SidekiqRetryQueueJob")
  end
end
