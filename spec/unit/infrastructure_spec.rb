RSpec.describe JobGuard::Infrastructure::WorkerSupervisor do
  subject(:supervisor) { described_class.new }

  after { supervisor.stop_all(JobGuard::Deadline.after(0.2)) }

  def ruby(code, id: "w1")
    supervisor.start(id: id, argv: [RbConfig.ruby, "-e", code], env: {}, chdir: workspace)
  end

  def wait_for_log(worker, text)
    JobGuard::Deadline.after(10).wait_until!(interval: 0.02) { worker.log_tail.include?(text) }
  end

  def soon(seconds = 5)
    JobGuard::Deadline.after(seconds)
  end

  it "stops a cooperative worker without force" do
    worker = ruby("trap(:TERM) { exit(0) }; $stdout.sync = true; puts :up; sleep")
    wait_for_log(worker, "up")
    report = supervisor.stop(worker, deadline: soon)

    expect(report).to have_attributes(exited: true, exit_status: 0, forced: false)
    expect(report).to be_clean
  end

  it "forces a worker that ignores TERM, together with its children" do
    worker = ruby("trap(:TERM) {}; $stdout.sync = true; fork { trap(:TERM) {}; sleep }; puts :up; sleep")
    wait_for_log(worker, "up")
    expect(worker.members.size).to eq(2)
    report = supervisor.stop(worker, deadline: soon(0.2))

    expect(report).to have_attributes(forced: true, remaining: [])
  end

  it "notices children that outlive their parent" do
    worker = ruby("$stdout.sync = true; fork { sleep }; puts :up")
    wait_for_log(worker, "up")
    JobGuard::Deadline.after(5).wait_until!(interval: 0.02) { !worker.leader_alive? }

    expect(worker).to be_alive
    expect(supervisor.stop(worker, deadline: soon(0.2))).to have_attributes(exited: false, forced: true, remaining: [])
  end

  it "counts a worker as running until its exit status is known" do
    worker = ruby("trap(:TERM) { exit(0) }; $stdout.sync = true; puts :up; sleep")
    wait_for_log(worker, "up")
    allow(JobGuard::Infrastructure::ProcessTable).to receive(:group_members).and_return([])

    expect(worker).to be_alive
    expect(supervisor.stop(worker, deadline: soon)).to have_attributes(exited: true, exit_status: 0)
  end

  it "refuses to signal processes it did not start" do
    outsider = Process.spawn("sleep", "30")
    stranger = described_class::OwnedWorker.new(id: "x", pid: outsider, reader: IO.pipe.first.tap(&:close))

    expect { supervisor.kill_member(outsider) }.to raise_error(JobGuard::ProcessOwnershipError)
    expect { supervisor.kill_member(Process.pid) }.to raise_error(JobGuard::ProcessOwnershipError)
    expect { supervisor.kill_member(-1) }.to raise_error(JobGuard::ProcessOwnershipError)
    expect { supervisor.stop(stranger, deadline: soon) }.to raise_error(JobGuard::ProcessOwnershipError)
    expect { supervisor.signal(stranger, :TERM) }.to raise_error(JobGuard::ProcessOwnershipError)
    expect(Process.kill(0, outsider)).to eq(1)
  ensure
    Process.kill(:KILL, outsider)
    Process.wait(outsider)
  end

  it "does not signal a worker that is already gone" do
    worker = ruby("exit 3")
    soon.wait_until!(interval: 0.02) { !worker.leader_alive? }

    expect { supervisor.signal(worker, :TERM) }.to raise_error(JobGuard::ProcessOwnershipError, /no longer running/)
    expect(supervisor.stop(worker, deadline: soon)).to have_attributes(exited: true, exit_status: 3, forced: false)
  end

  it "still sees and stops workers where /proc is missing" do
    allow(JobGuard::Infrastructure::ProcessTable).to receive(:linux?).and_return(false)
    worker = ruby("trap(:TERM) {}; $stdout.sync = true; puts :up; sleep")
    wait_for_log(worker, "up")

    expect(worker).to be_alive
    expect(JobGuard::Infrastructure::ProcessTable.running?(worker.pid)).to be(true)
    expect(JobGuard::Infrastructure::ProcessTable.with_environment("X", "1") + JobGuard::Infrastructure::ProcessTable.holding("/x")).to eq([])
    expect(supervisor.stop(worker, deadline: soon(0.2))).to have_attributes(exited: false, forced: true, remaining: [])
    expect(JobGuard::Infrastructure::ProcessTable.running?(worker.pid)).to be(false)
  end

  it "passes arguments without a shell" do
    worker = supervisor.start(id: "w", argv: [RbConfig.ruby, "-e", "puts ARGV", "$(touch pwned); `touch pwned`"], env: {}, chdir: workspace)
    wait_for_log(worker, "$(touch pwned); `touch pwned`")

    expect(File).not_to exist(File.join(workspace, "pwned"))
  end

  it "rejects commands that are not argument vectors" do
    ["ls", [], [1], ["a\0b"]].each do |argv|
      expect { supervisor.start(id: "w", argv: argv, env: {}, chdir: workspace) }.to raise_error(JobGuard::WorkerBootError)
    end
    expect { supervisor.start(id: "w", argv: ["/does/not/exist"], env: {}, chdir: workspace) }.to raise_error(JobGuard::WorkerBootError)
  end

  it "keeps only the end of a noisy log" do
    worker = ruby("puts 'x' * 500_000; puts 'last line'")
    wait_for_log(worker, "last line")

    expect(worker.log_tail(1_000_000).bytesize).to be <= described_class::LOG_LIMIT
  end
end

RSpec.describe JobGuard::Infrastructure::ResourceManifest do
  subject(:manifest) { described_class.new(File.join(workspace, "manifest.json"), run_id: "run") }

  it "releases in reverse order and records it on disk" do
    order = []
    manifest.register(:queue, "q") { order << :queue }
    manifest.register(:process_group, 42) { order << :process }

    expect(manifest.release_all).to be_empty
    expect(order).to eq(%i[process queue])
    expect(JSON.parse(File.read(manifest.path))["resources"]).to all(include("released_at" => String))
  end

  it "keeps going after a failure and reports it" do
    order = []
    manifest.register(:queue, "q") { order << :queue }
    manifest.register(:broken, "b") { raise IOError, "password=hunter2" }

    failures = manifest.release_all
    expect(order).to eq([:queue])
    expect(failures.map(&:message)).to contain_exactly(match(/could not release broken b: IOError/))
    expect(failures.first.message).not_to include("hunter2")
    expect(manifest.outstanding.map(&:type)).to eq(["broken"])
  end

  it "refuses resources it does not own" do
    foreign = described_class::Resource.new(type: "queue", id: "default")

    expect { manifest.release(foreign) }.to raise_error(JobGuard::OwnershipError)
    expect(manifest.owned?(:queue, "default")).to be(false)
  end
end

RSpec.describe JobGuard::Infrastructure::Ownership do
  let(:store) do
    Class.new do
      attr_accessor :marker, :filled

      def description = "test store"
      def read_marker = marker
      def write_marker(value) = self.marker = value
      def empty? = !filled
    end.new
  end

  it "claims an empty store once" do
    expect(described_class.claim!(store, "app")).to eq(:claimed)
    expect(described_class.claim!(store, "app")).to eq(:already_claimed)
    expect { described_class.verify!(store, "app") }.not_to raise_error
  end

  it "never claims a store that holds data" do
    store.filled = true

    expect { described_class.claim!(store, "app") }.to raise_error(JobGuard::OwnershipError, /already contains data/)
    expect(store.marker).to be_nil
  end

  it "refuses unmarked stores and stores of another owner" do
    expect { described_class.verify!(store, "app") }.to raise_error(JobGuard::OwnershipError, /no JobGuard ownership marker/)
    described_class.claim!(store, "other")
    expect { described_class.verify!(store, "app") }.to raise_error(JobGuard::OwnershipError, /another owner/)
    expect { described_class.claim!(store, "app") }.to raise_error(JobGuard::OwnershipError, /another owner/)
  end
end

RSpec.describe JobGuard::Infrastructure::Preflight do
  [{ "RAILS_ENV" => "production" }, { "RAILS_ENV" => "staging" }, { "RAILS_ENV" => "test", "RACK_ENV" => "production" }, { "RAILS_ENV" => "Test" },
   {}].each do |env|
    it "refuses #{env}" do
      expect { described_class.verify_environment!(env) }.to raise_error(JobGuard::UnsafeEnvironmentError)
    end
  end

  it "accepts the test environment" do
    expect { described_class.verify_environment!({ "RAILS_ENV" => "test" }) }.not_to raise_error
  end

  it "needs the opt-in marker" do
    [{}, { "JOBGUARD_ENABLED" => "0" }, { "JOBGUARD_ENABLED" => "true" }].each do |env|
      expect { described_class.verify_opt_in!(env) }.to raise_error(JobGuard::UnsafeEnvironmentError)
    end
  end
end

RSpec.describe JobGuard::Infrastructure::Endpoint do
  it "refuses hosts outside the list without naming them" do
    endpoint = described_class.new(role: "Sidekiq Redis", store: "redis", host: "cache.prod.internal", port: 6379, name: "0")

    expect { endpoint.verify_allowed!(["localhost"]) }.to raise_error(JobGuard::UnsafeEndpointError) { |error|
      expect(error.message).not_to include("cache.prod.internal")
    }
    expect(endpoint.to_h.to_s).not_to include("cache.prod.internal")
  end
end

RSpec.describe JobGuard::Infrastructure::PostgresDatabase do
  def database(**settings)
    config = Struct.new(:name, :adapter, :configuration_hash).new("primary", settings.delete(:adapter) || "postgresql", settings)
    described_class.new(config)
  end

  it "reads hosts the way libpq would" do
    with_env("PGHOST" => nil, "PGSERVICE" => nil, "PGHOSTADDR" => nil) do
      expect(database(database: "looks_like_test").endpoint.host).to eq("localhost")
      expect(database(host: "/var/run").endpoint.host).to eq("localhost")
      expect(database(host: "db.prod").endpoint.host).to eq("db.prod")
    end
    with_env("PGHOST" => "db.prod") { expect(database(database: "app_test").endpoint.host).to eq("db.prod") }
  end

  it "refuses a remote host even when the database name looks like a test database" do
    expect { database(host: "db.prod", database: "app_test").verify_host!(["localhost"]) }.to raise_error(JobGuard::UnsafeEndpointError)
  end

  it "refuses settings that hide the real host" do
    expect { database(host: "localhost", hostaddr: "10.0.0.1") }.to raise_error(JobGuard::UnsafeEndpointError)
    expect { database(service: "prod") }.to raise_error(JobGuard::UnsafeEndpointError)
  end

  it "refuses databases it cannot verify" do
    config = Struct.new(:name, :adapter, :configuration_hash).new("primary", "mysql2", {})
    expect { JobGuard::Infrastructure::Databases.build(config) }.to raise_error(JobGuard::PreflightError, /only verify ownership of PostgreSQL and SQLite/)
  end
end

RSpec.describe JobGuard::Infrastructure::AtomicFile do
  it "replaces files completely and leaves no temporary files" do
    path = File.join(workspace, "deep", "report.json")
    described_class.write(path, "one")
    described_class.write(path, "two")

    expect(File.read(path)).to eq("two")
    expect(Dir.children(File.dirname(path))).to eq(["report.json"])
  end
end

RSpec.describe JobGuard::Infrastructure::HttpFixture do
  require "net/http"

  def post(fixture, key: nil)
    headers = key ? { "Idempotency-Key" => key } : {}
    Net::HTTP.start("127.0.0.1", fixture.port, read_timeout: 0.2, max_retries: 0) { |http| http.post("/pay?token=abc", "{}", headers).code.to_i }
  rescue Net::ReadTimeout, EOFError
    :no_answer
  end

  it "follows its plan and separates requests from effects" do
    fixture = described_class.new(plan: [503, :timeout, :accept_then_drop, :ok], timeout_hold: 0.3).start
    answers = Array.new(5) { post(fixture, key: "k") }

    expect(answers).to eq([503, :no_answer, :no_answer, 200, 200])
    expect(fixture).to have_attributes(accepted_requests: 3, accepted_effects: 1, planned_failures: 3, failed_requests: 3)
    expect(fixture.requests.map(&:to_h).to_s).not_to include("token=abc")
  ensure
    fixture.stop
  end

  it "does not take a request to another path for a retry" do
    fixture = described_class.new(plan: [503, :ok]).start
    post(fixture)
    Net::HTTP.start("127.0.0.1", fixture.port) { |http| http.post("/receipt", "{}") }

    expect(fixture.retried_after_failure?).to be(false)
    expect(fixture.retried_after_failure?(anywhere: true)).to be(true)
    post(fixture)
    expect(fixture.retried_after_failure?).to be(true)
  ensure
    fixture.stop
  end

  it "counts requests without a key as separate effects" do
    fixture = described_class.new(plan: [:ok]).start
    2.times { post(fixture) }

    expect(fixture.accepted_effects).to eq(2)
  ensure
    fixture.stop
  end

  it "refuses unusable plans" do
    [[], [:explode], [99], nil].each { |plan| expect { described_class.new(plan: plan) }.to raise_error(JobGuard::DefinitionError) }
  end
end
