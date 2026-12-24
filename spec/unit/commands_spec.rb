require "openssl"
require "stringio"
require "jobguard/cli"
require "support/file_queue_adapter"

RSpec.describe JobGuard::Commands do
  let(:out) { StringIO.new }
  let(:err) { StringIO.new }

  around do |example|
    FileQueue.directory = File.join(workspace, "queue")
    FileUtils.mkdir_p([FileQueue.directory, File.join(workspace, "spec/jobguard/packs")])
    with_env("FILE_QUEUE_DIR" => FileQueue.directory, "JOBGUARD_ADAPTER" => nil) { example.run }
  end

  def cli(*)
    [out, err].each { |io| io.truncate(0) && io.rewind }
    JobGuard::CLI.new(out: out, err: err).call([*])
  end

  def path(name)
    File.join(workspace, name)
  end

  def configure
    File.write(path("spec/jobguard/config.rb"), <<~RUBY)
      JobGuard.configure do |config|
        config.app_root = #{workspace.inspect}
        config.adapter = :file_queue
        config.timeout_seconds = 6
        config.settle_seconds = 0.1
        config.teardown_timeout_seconds = 2
      end
    RUBY
  end

  def scenarios(job, file = "spec/jobguard/scenarios.rb")
    File.write(path(file), <<~RUBY)
      JobGuard.define("effect happens once") do
        name = "e-" + SecureRandom.hex(4)
        JobGuard.scenario(:duplicate_replay).job(#{job}, name).expect("effects", equals: 1) { FileQueueJob.effects(name) }
      end
    RUBY
    path(file)
  end

  it "turns a failure into a bundle, replays it and sees the fix through drift" do
    configure
    file = scenarios("EffectJob")
    expect(cli("run", "--app", workspace, "--file", file, "--format", "json", "--output", path("bad.json"))).to eq(1)
    expect(cli("bundle", "--report", path("bad.json"), "--output", path("bundles"))).to eq(0)
    bundle = Dir[path("bundles/*.json")].first
    JobGuard.reset!
    expect(cli("replay", bundle, "--app", workspace)).to eq(1)
    expect(out.string).to include("Reproduced.", "same configuration")

    JobGuard.reset!
    scenarios("OnceJob")
    expect(cli("replay", bundle, "--app", workspace)).to eq(2)
    expect(err.string).to include("has changed since")
    JobGuard.reset!
    expect(cli("replay", bundle, "--app", workspace, "--file", file, "--times", "2")).to eq(0)
    JobGuard.reset!
    expect(cli("run", "--app", workspace, "--file", file, "--format", "json", "--output", path("good.json"))).to eq(0)
    JobGuard.reset!
    scenarios("EffectJob")
    expect(cli("drift", "--app", workspace, "--baseline", path("good.json"), "--scenario", file)).to eq(1)
    expect(out.string).to include("duplicate effects")
    expect(cli("diff", "--baseline", path("good.json"), "--current", path("bad.json"), "--format", "json")).to eq(1)
    expect(JSON.parse(out.string)["summary"]).to include("regression" => 1)
  end

  it "shows reports, timelines, graphs, impact and badges" do
    timeline = [{ "seq" => 0, "event" => "enqueued", "at_ms" => 0, "source" => "runner", "process" => 1, "delivery" => 1 },
                { "seq" => 1, "event" => "attempt_started", "at_ms" => 3, "source" => "worker", "process" => 2, "delivery" => 1, "attempt" => 1,
                  "cause" => 0, "link" => "inferred" }]
    result = build_result(:failed, lineage: [lineage_entry(1, "PayJob")], timeline: timeline, timeline_notes: ["1 attempt(s) have no recorded end."])
    file = save_report([result], path("r.json"))

    expect(cli("timeline", file)).to eq(0)
    expect(out.string).to include("#1", "<- #0 (inferred)", "note: 1 attempt", "because: charges")
    expect(cli("graph", "--report", file, "--format", "dot")).to eq(0)
    expect(out.string).to include('"PayJob" -> "default"')
    expect(cli("impact", "--report", file, "--dependency", "default")).to eq(0)
    expect(out.string).to include("PayJob (observed)")
    expect(cli("impact", "--report", file, "--dependency", "nope")).to eq(2)
    expect(cli("badge", "--report", file)).to eq(0)
    expect(out.string).to start_with("<svg")
    expect(cli("report", file, "--format", "html", "--baseline", save_report(build_result, path("b.json")))).to eq(1)
    expect(out.string).to include("Changes since the baseline", "duplicate effects")
    expect(cli("report", file, "--baseline", path("b.json"))).to eq(2)
    expect(cli("report", file, "--only", "nothing")).to eq(2)
    expect(cli("report", save_report([], path("empty.json")))).to eq(2)
  end

  it "creates, inspects and verifies passports" do
    now = Time.now.utc.iso8601
    file = save_report(build_result(started_at: now, finished_at: now), path("r.json"))
    key = OpenSSL::PKey.generate_key("ED25519")
    File.write(path("k.pem"), key.private_to_pem)
    File.write(path("p.pem"), key.public_to_pem)

    expect(cli("passport", "create", "--report", file, "--sign-key", path("k.pem"), "--output", path("pass.json"))).to eq(0)
    expect(File.stat(path("pass.json")).mode & 0o077).to eq(0)
    expect(cli("passport", "inspect", path("pass.json"))).to eq(0)
    expect(cli("passport", "inspect", path("pass.json"), "--format", "json")).to eq(0)
    expect(cli("passport", "verify", path("pass.json"), "--public-key", path("p.pem"))).to eq(0)
    expect(out.string).to include("valid and signed by the given key")
    expect(cli("passport", "verify", path("pass.json"))).to eq(3)
    expect(out.string).to include("signature was NOT checked")
    expect(cli("passport", "create", "--report", file, "--output", path("plain.json"))).to eq(0)
    expect(cli("passport", "verify", path("plain.json"))).to eq(0)
    expect(out.string).to include("nothing shows who made it")
    File.write(path("pass.json"), File.read(path("pass.json")).sub("charge once", "charge twice"))
    expect(cli("passport", "verify", path("pass.json"), "--format", "json")).to eq(1)
    expect(cli("passport", "forge")).to eq(2)
    expect(cli("passport", "verify")).to eq(2)
  end

  it "runs a chaos experiment and one of its cases" do
    configure
    File.write(path("spec/jobguard/chaos.rb"), <<~RUBY)
      JobGuard.chaos("effect") do |experiment|
        name = "c-" + SecureRandom.hex(4)
        experiment.job(EffectJob, name).expect("effects", equals: 1) { FileQueueJob.effects(name) }
      end
    RUBY
    arguments = ["chaos", path("spec/jobguard/chaos.rb"), "--app", workspace, "--seed", "4"]
    expect(cli(*arguments, "--list")).to eq(0)
    listed = out.string[/(\h{10}) delivery twice/, 1]
    JobGuard.reset!
    expect(cli(*arguments, "--max-scenarios", "3", "--max-failures", "1", "--no-minimize", "--format", "json", "--save", path("chaos.json"))).to eq(1)
    expect(JSON.parse(out.string)["experiments"].first["cases"].last).to include("status" => "failed", "confirmed" => true, "minimal" => nil)
    expect(JobGuard::ReportFile.read(path("chaos.json")).results.last).to be_failed
    JobGuard.reset!
    expect(cli(*arguments, "--case", listed || "x")).to eq(listed ? 1 : 2)
    JobGuard.reset!
    expect(cli("chaos", scenarios("OnceJob"), "--app", workspace)).to eq(2)
  end

  it "lists and validates packs and runs one through its binding" do
    configure
    expect(cli("scenarios", "list", "--app", workspace)).to eq(0)
    expect(out.string).to include("payments", "workflow")
    expect(cli("scenarios", "validate", JobGuard::Pack::BUILT_IN)).to eq(0)
    File.write(path("spec/jobguard/packs/broken.yml"), "name: x\n")
    expect(cli("scenarios", "validate", path("spec/jobguard/packs"))).to eq(2)
    expect(out.string).to include("version must be 1")
    File.delete(path("spec/jobguard/packs/broken.yml"))

    expect(cli("run", "--app", workspace, "--pack", "email")).to eq(2)
    expect(err.string).to include("spec/jobguard/packs/email.rb")
    expect(cli("run", "--app", workspace, "--pack", "../email")).to eq(2)
    File.write(path("spec/jobguard/packs/email.rb"), <<~RUBY)
      JobGuard.pack(:email) do |check|
        name = "m-" + SecureRandom.hex(4)
        check.job(OnceJob, name).accepted { FileQueueJob.effects(name) }
      end
    RUBY
    JobGuard.reset!
    expect(cli("run", "--app", workspace, "--pack", "email")).to eq(0)
    expect(out.string).to include("Idempotency of email: held", "2 scenario(s): 2 passed")
  end

  it "explains retry policies and refuses unusable arguments" do
    configure
    expect(cli("retries", "--app", workspace, "--job", "OnceJob", "--job", "BrokenJob")).to eq(0)
    expect(out.string).to include("retry_on JobGuard::InjectedFault, 3 attempt(s)", "BrokenJob on file_queue")
    [
      %w[retries --job Nope], %w[matrix], %w[matrix x.rb], %w[matrix missing.rb --adapters a,b], %w[migrate], %w[migrate run], %w[replay], %w[diff],
      %w[drift], %w[bundle], %w[chaos], %w[scenarios], %w[graph --report none.json], ["matrix", "https://example.com/x.rb", "--adapters", "a,b"],
      %w[replay x.json --times 99], %w[timeline a b], %w[badge --format png]
    ].each { |arguments| expect(cli(*arguments)).to eq(2), arguments.inspect }
    JobGuard::CLI::COMMANDS.each_key do |command|
      expect(cli(command, "--help")).to eq(0), command
    end
  end
end
