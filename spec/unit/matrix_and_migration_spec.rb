RSpec.describe "comparing backends" do
  let(:program) { File.join(workspace, "jobguard.rb") }

  def comparison(reports, answers = {})
    File.write(program, <<~RUBY)
      require "json"
      adapter = ARGV[ARGV.index("--adapter") + 1]
      if ARGV.first == "run"
        text = JSON.parse(File.read("#{workspace}/reports.json"))[adapter]
        exit!(9) unless text
        File.write(ARGV[ARGV.index("--output") + 1], text)
        exit(1) if text.include?('"status": "failed"')
      else
        answer = JSON.parse(File.read("#{workspace}/answers.json")).dig(ARGV.first, adapter)
        answer ? puts(JSON.generate(answer)) : exit(2)
      end
    RUBY
    File.write(File.join(workspace, "reports.json"), JSON.generate(reports.transform_values { |list| list && JobGuard::Reporters::Json.render(list) }))
    File.write(File.join(workspace, "answers.json"), JSON.generate(answers))
    JobGuard::Comparison.new(adapters: reports.keys, arguments: [], command: [RbConfig.ruby, program], chdir: workspace, timeout: 20).call
  end

  def scenario(id, adapter, status = :passed, **)
    build_result(status, name: id, scenario: id, adapter: adapter, **)
  end

  it "shows what each backend did and never fills a gap" do
    reports = {
      "sidekiq" => [scenario("hard_kill", "sidekiq", job_outcome: "lost", facts: { "outcome_after_interruption" => "lost", "recovery" => "none" }),
                    scenario("transaction_rollback", "sidekiq", :unsupported)],
      "good_job" => [scenario("hard_kill", "good_job", facts: { "outcome_after_interruption" => "completed", "recovery" => "automatic" })]
    }
    matrix = JobGuard::Matrix.new(comparison(reports))
    rows = matrix.behaviours.to_h { |row| [row["name"], row["values"]] }

    expect(rows["killed worker"]).to eq("sidekiq" => "lost, recovery none", "good_job" => "completed, recovery automatic")
    expect(rows["enqueue and a rollback"]).to eq("sidekiq" => "unsupported: unsupported: it broke", "good_job" => "not tested")
    expect(rows["automatic retry"].values.uniq).to eq(["not tested"])
    expect(matrix.render("json")).to include("jobguard-matrix")
    expect(matrix.render("junit")).to include("<testcase")
    expect(matrix.render("html")).to include("Backends side by side", "lost, recovery none")
    expect(matrix.render("text")).to include("Behaviour", "killed worker")
  end

  it "keeps a backend without a report visible" do
    matrix = JobGuard::Matrix.new(comparison({ "sidekiq" => [scenario("baseline", "sidekiq")], "good_job" => nil }))
    expect(matrix.exit_code).to eq(2)
    expect(matrix.render("html")).to include("produced no report")
    expect(matrix.render("junit")).to match(/errors="1".*good_job/m)
    saved = JobGuard::ReportFile.new(JSON.parse(matrix.render("json"))).results
    expect(JobGuard::Status.exit_code_for(saved)).to eq(2)
  end

  def answers(target_attempts: 1, supported: true)
    job = ->(attempts, findings) { { "jobs" => [{ "job" => "PayJob", "max_attempts" => attempts, "findings" => findings }] } }
    capability = { "scenarios" => [{ "scenario" => "hard_kill", "supported" => supported, "note" => "no" }] }
    {
      "retries" => { "sidekiq" => job.call(26, []),
                     "solid_queue" => job.call(target_attempts, [{ "kind" => "never_retries", "detail" => "one error ends it" }]) },
      "capabilities" => { "sidekiq" => capability, "solid_queue" => capability }
    }
  end

  def migration(from, to, answer = answers)
    JobGuard::Migration.new(comparison({ "sidekiq" => from, "solid_queue" => to }, answer), from: "sidekiq", to: "solid_queue")
  end

  it "lists risks, settings, unsupported parts and next steps" do
    assessment = migration([scenario("duplicate_replay", "sidekiq")], [scenario("duplicate_replay", "solid_queue", :failed)], answers(supported: false))

    expect(assessment.exit_code).to eq(1)
    expect(assessment.risks.map(&:kind)).to eq(["duplicate_effects"])
    expect(assessment.unsupported).to eq(["hard_kill: no"])
    expect(assessment.configuration).to eq(["PayJob: up to 26 attempts on sidekiq, 1 on solid_queue", "PayJob: one error ends it"])
    expect(assessment.advice.first).to include("idempotent")
    expect(assessment.to_text).to include("Nothing was migrated", "Fails on solid_queue", "retry_exhaustion was not decided")
    expect(assessment.to_h).to include("format" => "jobguard-migration", "exit_code" => 1)
  end

  it "is not a pass until every essential scenario was decided on the target" do
    all = ->(adapter, list) { list.map { |id| scenario(id, adapter) } }
    essential = JobGuard::Migration::ESSENTIAL
    expect(migration(all.call("sidekiq", essential), all.call("solid_queue", essential)).exit_code).to eq(0)
    expect(migration(all.call("sidekiq", essential.drop(1)), all.call("solid_queue", essential.drop(1))).exit_code).to eq(3)
    broken = essential.map { |id| scenario(id, "sidekiq", :infrastructure_error) }
    expect(migration(broken, all.call("solid_queue", essential)).exit_code).to eq(3)
    lost = all.call("solid_queue", essential.drop(1)) + [scenario(essential.first, "solid_queue", :inconclusive)]
    expect(migration(all.call("sidekiq", essential), lost).exit_code).to eq(3)
  end

  it "admits when settings or a backend could not be read" do
    blind = migration([scenario("baseline", "sidekiq")], [scenario("baseline", "solid_queue")], {})
    expect(blind.configuration).to eq(["the retry settings could not be read on both backends"])
    expect(blind.unsupported.first).to include("could not be read")
    expect(migration([scenario("baseline", "sidekiq")], nil).exit_code).to eq(2)
  end
end
