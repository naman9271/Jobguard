require "json_schemer"
require "support/demo"

RSpec.describe "real workers" do
  after { expect(Demo.leftovers).to eq(Demo::CLEAN) }

  def schema
    registry = ->(uri) { JSON.parse(File.read(File.expand_path("../../schemas/#{File.basename(uri.path)}", __dir__))) }
    JSONSchemer.schema(registry.call(URI("x:/report-v1.json")), ref_resolver: registry, format: true)
  end

  kill_outcomes = { "sidekiq" => "lost", "solid_queue" => "failed", "good_job" => "completed" }
  leaks = { "sidekiq" => true, "solid_queue" => true, "good_job" => false }

  kill_outcomes.each do |adapter, kill_outcome|
    describe adapter do
      it "passes every scenario for correctly written jobs" do
        outcome = Demo.run("safe_scenarios", adapter: adapter)

        expect(outcome.statuses.values.uniq).to eq(["passed"]), outcome.statuses.inspect
        expect(outcome.report["results"].map { |item| item["scenario"] }).to match_array(JobGuard::Scenarios.ids.map(&:to_s))
        expect(outcome.exit_code).to eq(0)
        expect(schema.validate(outcome.report).map { |error| error["error"] }).to be_empty
        expect(outcome.result("killed import never duplicates rows")["job_outcome"]).to eq(kill_outcome)
        expect(outcome.result("retry after the charge keeps one charge").dig("evidence", "facts", "retry_mechanism")).to eq("active_job")
        expect(outcome.result("concurrent delivery creates one receipt").dig("evidence", "facts", "overlapping_processes")).to eq(2)
      end

      it "fails the same expectations for broken jobs" do
        outcome = Demo.run("unsafe_scenarios", adapter: adapter)

        expect(outcome.statuses.values).to eq(["failed"] * 5), outcome.statuses.inspect
        expect(outcome.exit_code).to eq(1)
        expect(outcome.report["results"].map { |item| item["errors"] }).to all(be_empty)
      end

      it "tells careful email and webhook jobs from careless ones" do
        outcome = Demo.run("recipe_scenarios", adapter: adapter)

        expect(outcome.statuses).to eq(
          "careful email is sent once" => "passed", "careless email is sent once" => "failed",
          "careful webhook has one effect" => "passed", "careless webhook has one effect" => "failed"
        )
      end

      it "shows what an early enqueue does with this queue topology" do
        outcome = Demo.run("premature_scenarios", adapter: adapter)
        expected = leaks.fetch(adapter) ? "failed" : "passed"

        expect(outcome.statuses.values).to eq([expected, expected])
      end

      it "keeps unclear, broken and unsupported runs apart" do
        outcome = Demo.run(File.join(Demo::SCENARIOS, "edge_cases.rb"), adapter: adapter)

        expect(outcome.statuses).to include(
          "job without a retry policy" => "unsupported", "checkpoint that is never reached" => "inconclusive",
          "broken probe" => "infrastructure_error", "discarded job" => "passed", "manual recovery after a kill" => "passed"
        )
        expect(outcome.exit_code).to eq(2)
        expect(outcome.out).not_to match(/hunter2|jane@example\.com/)
        recovery = outcome.result("manual recovery after a kill").dig("evidence", "facts", "recovery")
        expect(recovery).to eq(
          { "sidekiq" => "manual: manual_reenqueue", "solid_queue" => "manual: solid queue failed job retry", "good_job" => "automatic" }.fetch(adapter)
        )
        if adapter == "sidekiq"
          expect(outcome.statuses).to include("native baseline" => "passed", "native retry" => "passed")
          expect(outcome.result("native retry").dig("evidence", "facts", "retry_mechanism")).to eq("sidekiq")
        else
          expect(outcome.statuses["native job on the wrong backend"]).to eq("unsupported")
        end
      end

      it "meets the adapter contract" do
        out, err, status = Demo.capture("bundle", "exec", "rspec", "spec/contract", "spec/reliability", env: { "JOBGUARD_ADAPTER" => adapter })

        expect(status).to be_success, "#{out}\n#{err}"
        expect(out).to match(/1\d examples, 0 failures/)
      end

      it "keeps simultaneous runs apart" do
        outcomes = Array.new(2) do
          Thread.new { Demo.run("safe_scenarios", adapter: adapter, arguments: ["--only", "charge"]) }
        end.map(&:value)

        expect(outcomes.map(&:exit_code)).to eq([0, 0]), outcomes.map(&:statuses).inspect
      end
    end
  end

  it "finds a leaked job on whatever queue it went to" do
    outcome = Demo.run(File.join(Demo::SCENARIOS, "rerouted.rb"), adapter: "sidekiq")

    expect(outcome.statuses.values).to eq(["failed"]), outcome.report["results"].inspect
    expect(outcome.result("rolled back but rerouted")["violations"].join).to include("still reached the queue")
    expect(Demo.redis { |client| client.call("LLEN", "queue:rerouted") }).to eq(0)
  end

  it "does not blame the job when the runner is slow to notice its own commit" do
    outcome = Demo.run(File.join(Demo::SCENARIOS, "slow_commit.rb"), adapter: "sidekiq")

    expect(outcome.statuses.values).to eq(["passed"]), outcome.report["results"].inspect
  end

  it "sees that Solid Queue follows the transaction when it shares the database" do
    shared = { "DEMO_SHARED_QUEUE" => "1" }
    premature = Demo.run("premature_scenarios", adapter: "solid_queue", env: shared)

    expect(premature.statuses.values).to eq(%w[passed passed])
    expect(premature.report["results"].first.dig("evidence", "facts", "queue_topology")).to eq("shared")
    expect(Demo.run("safe_scenarios", adapter: "solid_queue", env: shared, arguments: ["--only", "charge"]).exit_code).to eq(0)
  end

  it "works from Minitest" do
    out, err, status = Demo.capture("bundle", "exec", "ruby", "-Itest", "test/reliability/payment_test.rb")

    expect(status).to be_success, "#{out}\n#{err}"
    expect(out).to include("2 runs", "0 failures, 0 errors")
  end

  it "compares backends in separate processes and shows the differences" do
    outcome = Demo.jobguard(
      "compare", "--adapters", "sidekiq,solid_queue", "--file", "spec/jobguard/safe_scenarios.rb", "--only", "killed import", "--format", "json"
    )
    comparison = JSON.parse(outcome.out)

    expect(outcome.exit_code).to eq(0)
    expect(comparison["scenarios"].first["statuses"]).to eq("sidekiq" => "passed", "solid_queue" => "passed")
    expect(comparison["scenarios"].first["differences"]).to include("field" => "job outcome", "values" => { "sidekiq" => "lost", "solid_queue" => "failed" })
  end

  it "says when a direct replay was not a queue test" do
    outcome = Demo.run("safe_scenarios", adapter: "direct", arguments: ["--only", "duplicate delivery"])

    expect(outcome.report["results"].map { |item| [item["mode"], item["status"]] }).to eq([%w[direct_replay passed]])
  end
end
