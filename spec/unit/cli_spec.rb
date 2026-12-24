require "stringio"
require "support/file_queue_adapter"
require "jobguard/cli"
require "jobguard/cleanup"
require "json_schemer"

RSpec.describe JobGuard::CLI do
  let(:out) { StringIO.new }
  let(:err) { StringIO.new }

  around do |example|
    FileQueue.directory = File.join(workspace, "queue")
    with_env("FILE_QUEUE_DIR" => FileQueue.directory, "JOBGUARD_ADAPTER" => nil) { example.run }
  end

  def cli(*arguments, input: StringIO.new)
    described_class.start(arguments, out: out, err: err, input: input)
  end

  def terminal(answer)
    StringIO.new(answer).tap { |input| input.define_singleton_method(:tty?) { true } }
  end

  def scenario_file(body)
    File.join(workspace, "scenarios.rb").tap { |path| File.write(path, body) }
  end

  def run_file(body, *)
    cli("run", "--app", workspace, "--adapter", "file_queue", "--file", scenario_file(body), *)
  end

  it "prints help and the version" do
    expect(cli).to eq(0)
    expect(cli("run", "--help")).to eq(0)
    expect(cli("version")).to eq(0)
    expect(out.string).to include("Exit codes", "--file PATH", JobGuard::VERSION)
  end

  it "answers misuse with exit code 2" do
    [["fly"], ["run"], ["run", "--nope"], ["run", "extra"], ["run", "--file", "https://example.com/x.rb"], ["run", "--file", "missing.rb"],
     ["run", "--format", "pdf"], ["compare", "--file", "x"]].each { |arguments| expect(cli(*arguments)).to eq(2) }
    expect(err.string).to include("unknown command", "scenario files must be local paths")
  end

  it "refuses another environment before loading the application" do
    FileUtils.mkdir_p(File.join(workspace, "config"))
    File.write(File.join(workspace, "config/environment.rb"), "raise 'loaded'")

    expect(with_env("RAILS_ENV" => "production") { cli("doctor", "--app", workspace, "--adapter", "file_queue") }).to eq(2)
    expect(err.string).to include("refusing to run")
  end

  it "runs a file and writes the report" do
    body = 'JobGuard.define("works") { JobGuard.scenario(:baseline).job(EffectJob, "x").expect("e", equals: 1) { FileQueueJob.effects("x") } }'
    output = File.join(workspace, "out/report.json")

    expect(run_file(body, "--format", "json", "--output", output)).to eq(0)
    expect(JSON.parse(File.read(output))).to include("exit_code" => 0, "summary" => include("passed" => 1))
  end

  it "never uses the exit code of a violated expectation for broken Ruby" do
    expect(run_file("nonsense(")).to eq(2)
    expect(run_file("require 'no_such_library'")).to eq(2)
    expect(run_file("raise 'token=abc123456'")).to eq(2)
    expect(run_file('JobGuard.define("x") { nil.oops }')).to eq(2)
    expect(err.string).to include("SyntaxError", "LoadError", "RuntimeError: token=[REDACTED]", "NoMethodError", "scenarios.rb:1")
  end

  it "keeps every result and applies exit code precedence" do
    body = <<~RUBY
      job = ->(id, name) { JobGuard.scenario(id).job(EffectJob, name) }
      JobGuard.define("good") { job.(:baseline, "a").expect("e", equals: 1) { 1 } }
      JobGuard.define("bad") { job.(:baseline, "b").expect("e", equals: 1) { 2 } }
      JobGuard.define("unclear") { job.(:retry_after_failure, "c").fault(:raise_once, checkpoint: :nowhere).expect("e", equals: 1) { 1 } }
    RUBY

    expect(run_file(body, "--format", "json")).to eq(3)
    expect(JSON.parse(out.string)["results"].map { |item| item["status"] }).to eq(%w[passed failed inconclusive])
    JobGuard.reset!
    expect(run_file(body, "--only", "bad")).to eq(1)
  end

  it "reports a broken definition without losing the other results" do
    good = '{ JobGuard.scenario(:baseline).job(EffectJob, "x").expect("e", at_least: 1) { FileQueueJob.effects("x") } }'
    body = "JobGuard.define('one') #{good}\nJobGuard.define('broken') { raise 'token=abc123456' }\nJobGuard.define('two') #{good}"

    expect(run_file(body, "--format", "json")).to eq(2)
    report = JSON.parse(out.string)
    expect(report["results"].map { |item| item["status"] }).to eq(%w[passed infrastructure_error passed])
    expect(report["results"][1]["errors"].first).to include("category" => "definition", "message" => "token=[REDACTED]")
    registry = ->(uri) { JSON.parse(File.read(File.expand_path("../../schemas/#{File.basename(uri.path)}", __dir__))) }
    expect(JSONSchemer.schema(registry.call(URI("x:/report-v1.json")), ref_resolver: registry, format: true).validate(report).to_a).to be_empty

    %w[text junit html].each do |format|
      JobGuard.reset!
      expect(run_file(body, "--format", format, "--only", "broken")).to eq(2)
    end
    expect(out.string).to include("ERROR: the experiment itself broke", 'classname="jobguard.file_queue.definition"', "not started")
  end

  it "never lets exit or an unusual exception hide a violated expectation" do
    code = run_file(<<~RUBY, "--format", "json")
      JobGuard.define("violated") { JobGuard.scenario(:baseline).job(EffectJob, "x").expect("e", equals: 2) { FileQueueJob.effects("x") } }
      JobGuard.define("exits in a probe") { JobGuard.scenario(:baseline).job(EffectJob, "y").expect("e", equals: 1) { exit } }
      JobGuard.define("exits in a definition") { exit }
      JobGuard.define("odd arguments") { JobGuard.scenario(:baseline).job(EffectJob) { raise Exception, "odd" }.expect("e", equals: 1) { 1 } }
    RUBY

    expect(code).to eq(2)
    expect(JSON.parse(out.string)["results"].map { |result| result["status"] }).to eq(%w[failed infrastructure_error infrastructure_error infrastructure_error])
    expect(run_file("exit")).to eq(2)
  end

  it "refuses an unusable output path before running anything" do
    body = 'JobGuard.define("x") { File.write("ran", "") }'

    expect(run_file(body, "--output", workspace)).to eq(2)
    expect(err.string).to include("points at a directory")
    expect(File).not_to exist("ran")
  end

  it "refuses files without usable scenarios" do
    expect(run_file("")).to eq(2)
    expect(run_file('JobGuard.define("x") { 42 }')).to eq(2)
    expect(err.string).to include("no scenario matched", "must return JobGuard.scenario")
  end

  it "reports doctor checks and stops at the first failure" do
    expect(cli("doctor", "--app", workspace, "--adapter", "file_queue")).to eq(0)
    expect(with_env("JOBGUARD_ENABLED" => nil) { cli("doctor", "--app", workspace, "--adapter", "file_queue", "--format", "json") }).to eq(2)
    checks = JSON.parse(out.string[/^\{.*\z/m])["checks"]
    expect(checks.map { |check| check["ok"] }).to eq([true, false] + ([false] * 6))
  end

  it "lists capabilities" do
    expect(cli("capabilities", "--app", workspace, "--adapter", "file_queue")).to eq(0)
    expect(out.string).to include("yes baseline", "no  transaction_commit — files know nothing about transactions")
  end

  it "creates a configuration only when asked and never overwrites it" do
    FileUtils.mkdir_p(File.join(workspace, "spec"))
    path = File.join(workspace, "spec/jobguard/config.rb")

    expect(cli("init", "--app", workspace)).to eq(2)
    expect(File).not_to exist(path)
    expect(cli("init", "--app", workspace, "--yes")).to eq(0)
    expect(File.read(path)).to include('ENV.fetch("JOBGUARD_ADAPTER", "sidekiq")')
    File.write(path, "mine")
    expect(cli("init", "--app", workspace, "--yes")).to eq(2)
    expect(File.read(path)).to eq("mine")
  end

  it "asks in a terminal and takes no for an answer" do
    expect(cli("init", "--app", workspace, input: terminal("n\n"))).to eq(2)
    expect(cli("init", "--app", workspace, input: terminal(""))).to eq(2)
    expect(File).not_to exist(File.join(workspace, "test/jobguard/config.rb"))
    expect(cli("init", "--app", workspace, input: terminal("Y\n"))).to eq(0)
    expect(File).to exist(File.join(workspace, "test/jobguard/config.rb"))
  end

  it "refuses a comparison it cannot make before starting anything" do
    [%w[--file x.rb], %w[--adapters a,b --format html --file x.rb], %w[--adapters a,b]].each { |arguments| expect(cli("compare", *arguments)).to eq(2) }
    expect(err.string).to include("needs --adapters", "at least one scenario file")
  end

  it "explains missing configuration and adapters" do
    expect(cli("doctor", "--app", workspace, "--config", "nope.rb")).to eq(2)
    expect(cli("doctor", "--app", workspace)).to eq(2)
    expect(err.string).to include("configuration file nope.rb does not exist", "no adapter selected")
  end

  it "has nothing to clean up in a fresh project" do
    expect(cli("cleanup", "--app", workspace, "--adapter", "file_queue")).to eq(0)
    expect(out.string).to include("Nothing to clean up")
  end

  describe JobGuard::Cleanup do
    let(:config) { build_config }
    let(:run_id) { "20261224000000-0123456789" }
    let(:directory) { File.join(config.artifacts_path, "runs", run_id) }

    def manifest(**changes)
      FileUtils.mkdir_p(directory)
      content = { "run_id" => run_id, "runner_pid" => 2**22, "adapter" => "file_queue",
                  "resources" => [{ "type" => "queue", "id" => "jobguard_#{run_id.delete("-")}" }] }
      File.write(File.join(directory, "manifest.json"), JSON.generate(content.merge(changes.transform_keys(&:to_s))))
    end

    it "stops only processes that carry the run id" do
      manifest
      owned = Process.spawn({ "JOBGUARD_RUN_ID" => run_id }, "sleep", "60")
      other = Process.spawn({ "JOBGUARD_RUN_ID" => "someone-else" }, "sleep", "60")
      reaper = Process.detach(owned)

      expect(described_class.new(config).call.map(&:action)).to eq([:cleaned])
      expect(reaper.value.termsig).to eq(Signal.list["TERM"])
      expect(Process.kill(0, other)).to eq(1)
      expect(File).not_to exist(directory)
    ensure
      Process.kill(:KILL, other)
      Process.wait(other)
    end

    it "recognises a worker that hides its environment behind a new process title" do
      manifest
      handle = File.join(directory, JobGuard::Infrastructure::ResourceManifest::WORKER_HANDLE)
      FileUtils.touch(handle)
      owned = Process.spawn({ "JOBGUARD_RUN_ID" => nil }, "sleep", "60", 9 => handle)
      reaper = Process.detach(owned)

      expect(described_class.new(config).call.map(&:action)).to eq([:cleaned])
      expect(reaper.value.termsig).to eq(Signal.list["TERM"])
    end

    it "verifies the stores of the crashed run before touching its queue" do
      store = Class.new do
        def endpoint = JobGuard::Infrastructure::Endpoint.new(role: "store", store: "files", host: "db.prod", port: 1, name: "x")
        def verify_host!(hosts) = endpoint.verify_allowed!(hosts)
      end.new
      FileQueueAdapter.extra_stores = [store]
      FileQueueAdapter.cleaned = nil
      manifest

      outcome = described_class.new(config).call.first
      expect(outcome).to have_attributes(action: :failed, detail: include("not in allowed_hosts"))
      expect(FileQueueAdapter.cleaned).to be_nil
      expect(File).to exist(directory)
    ensure
      FileQueueAdapter.extra_stores = nil
    end

    it "reports a damaged manifest and carries on" do
      manifest(adapter: nil)

      expect(described_class.new(config).call.map(&:action)).to eq([:failed])
    end

    it "leaves foreign directories, active runs and mismatched manifests alone" do
      FileUtils.mkdir_p(File.join(config.artifacts_path, "runs", "precious"))
      manifest(run_id: "other")
      expect(described_class.new(config).call.map(&:action)).to eq([:skipped])

      expect(Dir.children(File.join(config.artifacts_path, "runs"))).to include("precious", run_id)
    end

    def leave_run(machine)
      id = JobGuard::Runner.generate_run_id
      path = File.join(config.artifacts_path, "runs", id)
      FileUtils.mkdir_p(path)
      File.write(File.join(path, "manifest.json"), JSON.generate("run_id" => id, "runner_pid" => 1, "machine" => machine, "adapter" => "file_queue"))
      path
    end

    it "trusts the lock of the runner, not a process number that another container may reuse" do
      path = leave_run(JobGuard::Infrastructure::RunLock.machine)
      lock = JobGuard::Infrastructure::RunLock.new(path)
      expect(described_class.new(config).call.map { |outcome| [outcome.action, outcome.detail] }).to eq([[:skipped, described_class::ACTIVE]])
      expect(File).to exist(path)

      lock.release
      expect(described_class.new(config).call.map(&:action)).to eq([:cleaned])
      expect(File).not_to exist(path)
    end

    it "waits before it removes a recent run of another machine" do
      path = leave_run("another-kernel")
      expect(described_class.new(config).call.map(&:action)).to eq([:skipped])
      old = path.sub(File.basename(path), "20200101000000-0123456789")
      File.rename(path, old)
      File.write(File.join(old, "manifest.json"), File.read(File.join(old, "manifest.json")).sub(File.basename(path), File.basename(old)))
      expect(described_class.new(config).call.map(&:action)).to eq([:cleaned])
    end
  end
end
