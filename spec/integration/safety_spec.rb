require "support/demo"

RSpec.describe "safety" do
  heartbeat = /\A(process_cleanup|[^:]+:\d+:\h{12}(:work)?)\z/

  define_method(:snapshot) do
    {
      redis: Demo.redis { |client| client.call("KEYS", "*").grep_v(heartbeat).sort },
      orders: Demo.postgres { |db| db.exec("SELECT count(*) FROM orders").first["count"] }
    }
  end

  def refuse(*arguments, env: {})
    before = snapshot
    outcome = Demo.jobguard(*arguments, env: env)
    expect(outcome.exit_code).to eq(2)
    expect(snapshot).to eq(before)
    outcome
  end

  def baseline
    ["run", "--adapter", "sidekiq", "--file", "spec/jobguard/safe_scenarios.rb", "--only", "baseline"]
  end

  %w[production staging development].each do |name|
    it "refuses #{name} before any write" do
      expect(refuse(*baseline, env: { "RAILS_ENV" => name }).err).to include("refusing to run")
    end
  end

  it "refuses without the opt-in marker" do
    outcome = Demo.jobguard(*baseline, env: { "JOBGUARD_ENABLED" => nil })

    expect(outcome.exit_code).to eq(2)
    expect(outcome.out).to include("JOBGUARD_ENABLED=1 is not set")
    expect(outcome.out).to include("Deliveries: 0")
  end

  it "refuses endpoints outside the allowed hosts" do
    skip "needs services on another host name" unless ENV["POSTGRES_HOST"] == "postgres"
    outcome = refuse("doctor", "--config", File.join(Demo::SCENARIOS, "narrow_hosts.rb"))

    expect(outcome.out).to include("FAIL endpoints", "not in allowed_hosts")
  end

  it "refuses databases that Rails hides from its own tasks" do
    outcome = refuse("doctor", "--adapter", "sidekiq", "--config", File.join(Demo::SCENARIOS, "hidden_database.rb"))

    expect(outcome.out).to include('FAIL endpoints: database "shadow" points at a host that is not in allowed_hosts')
  end

  %w[sidekiq solid_queue good_job].each do |adapter|
    it "refuses a #{adapter} worker that would use a store nobody claimed" do
      config = File.join(Demo::SCENARIOS, "diverted_worker.rb")
      outcome = Demo.jobguard("run", "--adapter", adapter, "--file", "spec/jobguard/safe_scenarios.rb", "--only", "baseline", "--config", config)

      expect(outcome.exit_code).to eq(2)
      expect(outcome.out).to include("the worker process refused to start", "no JobGuard ownership marker")
      expect(Demo.redis(database: 9) { |client| client.call("DBSIZE") }).to eq(0)
      expect(Demo.leftovers).to eq(Demo::CLEAN)
    end
  end

  it "refuses a worker that uses another database than the runner, even a claimed one" do
    outcome = Demo.jobguard(*baseline, "--config", File.join(Demo::SCENARIOS, "other_database.rb"))

    expect(outcome.exit_code).to eq(2)
    expect(outcome.out).to include('database "primary" is not the one the runner uses')
  end

  it "refuses an unmarked Redis database and leaves it untouched" do
    url = ENV.fetch("REDIS_URL", "redis://127.0.0.1:6399/0").sub(%r{/\d+\z}, "/7")
    outcome = Demo.jobguard(*baseline, env: { "REDIS_URL" => url })

    expect(outcome.exit_code).to eq(2)
    expect(outcome.out).to include("no JobGuard ownership marker")
    expect(Demo.redis(database: 7) { |client| client.call("DBSIZE") }).to eq(0)
  end

  it "never claims stores that hold data" do
    url = ENV.fetch("REDIS_URL", "redis://127.0.0.1:6399/0").sub(%r{/\d+\z}, "/8")
    Demo.redis(database: 8) { |client| client.call("SET", "customers", "precious") }
    outcome = Demo.jobguard("claim", "--adapter", "sidekiq", "--yes", env: { "REDIS_URL" => url })

    expect(outcome.exit_code).to eq(2)
    expect(outcome.err).to include("already contains data")
    expect(Demo.redis(database: 8) { |client| client.call("KEYS", "*") }).to eq(["customers"])
  ensure
    Demo.redis(database: 8) { |client| client.call("DEL", "customers") }
  end

  it "refuses a test-looking database that lost its marker" do
    marker = "jobguard:owned:v1:rails_demo"
    Demo.postgres do |db|
      db.exec("INSERT INTO orders (amount_cents, created_at, updated_at) VALUES (4200, now(), now())")
      db.exec("COMMENT ON DATABASE jobguard_demo_test IS NULL")
    end

    expect(refuse("doctor", "--adapter", "sidekiq").out).to include('database "primary" has no JobGuard ownership marker')
    expect(refuse("claim", "--adapter", "sidekiq", "--yes").err).to include("already contains data")
  ensure
    Demo.postgres { |db| db.exec("COMMENT ON DATABASE jobguard_demo_test IS '#{marker}'") }
  end

  it "needs a confirmation to claim" do
    outcome = Demo.jobguard("claim", "--adapter", "sidekiq")

    expect(outcome.exit_code).to eq(2)
    expect(outcome.err).to include("nothing was claimed")
  end

  it "never passes in fake mode, even with a trivially true expectation" do
    outcome = Demo.run(File.join(Demo::SCENARIOS, "fake_mode.rb"), adapter: "sidekiq")

    expect(outcome.exit_code).to eq(2)
    expect(outcome.result("fake mode")["errors"].first["message"]).to include("fake testing mode")
  end

  it "never runs, moves or removes Sidekiq jobs of others" do
    job = ->(id, **extra) { JSON.generate({ class: "EdgeCases::NativeChildJob", args: [], jid: id, queue: "reports", retry: 5 }.merge(extra)) }
    waiting = job.call("a" * 24)
    due = job.call("b" * 24, retry_queue: "low")
    Demo.redis do |client|
      client.call("LPUSH", "queue:reports", waiting)
      client.call("ZADD", "schedule", Time.now.to_f - 1, due)
    end
    outcome = Demo.run("safe_scenarios", adapter: "sidekiq", env: { "DEMO_CAPSULE" => "1" }, arguments: ["--only", "retry after the charge"])
    left = Demo.redis { |client| client.call("LRANGE", "queue:reports", 0, -1) }.map { |item| JSON.parse(item) }

    expect(left.map { |item| item["jid"] }).to contain_exactly("a" * 24, "b" * 24)
    expect(left.find { |item| item["jid"].start_with?("b") }).to include("retry_queue" => "low", "queue" => "reports")
    expect(outcome.report["results"].flat_map { |item| item["limitations"] }.join).not_to include("enqueued")
  ensure
    Demo.redis { |client| client.call("DEL", "queue:reports", "schedule") }
  end

  it "leaves unrelated queue and database records alone" do
    queue = "sentinel_#{Process.pid}"
    Demo.redis do |client|
      client.call("LPUSH", "queue:#{queue}", '{"jid":"sentinel"}')
      client.call("ZADD", "dead", Time.now.to_i, "{\"queue\":\"#{queue}\",\"jid\":\"dead-sentinel\"}")
    end
    Demo.postgres("jobguard_demo_test_queue") do |db|
      db.exec("INSERT INTO solid_queue_jobs (queue_name, class_name, created_at, updated_at) VALUES ('#{queue}', 'Sentinel', now(), now())")
    end
    order = Demo.postgres { |db| db.exec("INSERT INTO orders (amount_cents, created_at, updated_at) VALUES (1, now(), now()) RETURNING id").first["id"] }

    %w[sidekiq solid_queue].each { |adapter| expect(Demo.run("safe_scenarios", adapter: adapter, arguments: ["--only", "baseline"]).exit_code).to eq(0) }

    expect(Demo.redis { |client| [client.call("LLEN", "queue:#{queue}"), client.call("ZCARD", "dead")] }).to eq([1, 1])
    expect(Demo.postgres("jobguard_demo_test_queue") { |db| db.exec("SELECT 1 FROM solid_queue_jobs WHERE queue_name = '#{queue}'").ntuples }).to eq(1)
    expect(Demo.postgres { |db| db.exec("SELECT state FROM orders WHERE id = #{order}").first["state"] }).to eq("pending")
  ensure
    Demo.redis { |client| client.call("DEL", "queue:#{queue}", "dead") }
    Demo.postgres("jobguard_demo_test_queue") { |db| db.exec("DELETE FROM solid_queue_jobs WHERE queue_name = '#{queue}'") }
  end

  describe "when the runner disappears" do
    let(:marker) { File.join(workspace, "probe") }
    let(:runner_log) { File.join(workspace, "runner.log") }

    def start_runner(adapter)
      pid = Bundler.with_original_env do
        Process.spawn(
          Demo.environment("PROBE_MARKER" => marker), "bundle", "exec", "jobguard", "run", "--adapter", adapter,
          "--file", File.join(Demo::SCENARIOS, "hanging.rb"), chdir: Demo::ROOT, %i[out err] => runner_log
        )
      end
      JobGuard::Deadline.after(60).wait_until!(interval: 0.1) { File.exist?(marker) || Process.wait(pid, Process::WNOHANG) }
      raise "the runner ended early: #{File.read(runner_log)}" unless File.exist?(marker)

      expect(Demo.processes - [pid]).not_to be_empty
      pid
    end

    it "stops owned workers after an interrupt" do
      pid = start_runner("solid_queue")
      Process.kill(:INT, pid)
      _, status = Process.wait2(pid)

      expect(status.exitstatus).to eq(2)
      expect(Demo.leftovers).to eq(Demo::CLEAN)
    end

    %w[sidekiq solid_queue good_job].each do |adapter|
      it "finds #{adapter} workers that are still running when their runner is gone" do
        pid = start_runner(adapter)
        Process.kill(:STOP, *(Demo.processes - [pid]))
        Process.kill(:KILL, pid)
        Process.wait(pid)
        outcome = Demo.jobguard("cleanup", "--adapter", adapter)

        expect(outcome.exit_code).to eq(0), outcome.out
        expect(Demo.leftovers).to eq(Demo::CLEAN)
      end

      it "lets #{adapter} workers stop themselves after a hard kill, and cleans up later" do
        pid = start_runner(adapter)
        Process.kill(:KILL, pid)
        Process.wait(pid)
        JobGuard::Deadline.after(30).wait_until!(interval: 0.2) { Demo.processes.empty? }
        outcome = Demo.jobguard("cleanup", "--adapter", adapter)

        expect(outcome.exit_code).to eq(0), outcome.err
        expect(outcome.out).to include("cleaned")
        expect(Demo.leftovers).to eq(Demo::CLEAN)
      end
    end
  end
end
