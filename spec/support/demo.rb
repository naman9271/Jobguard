require "bundler"
require "json"
require "open3"
require "pg"
require "redis_client"

module Demo
  ROOT = File.expand_path("../../examples/rails_demo", __dir__)
  SCENARIOS = File.expand_path("../integration/scenarios", __dir__)
  Outcome = Struct.new(:exit_code, :report, :out, :err) do
    def result(name)
      report["results"].find { |item| item["name"] == name } || raise("no result named #{name}\n#{err}")
    end

    def statuses
      report["results"].to_h { |item| [item["name"], item["status"]] }
    end
  end

  module_function

  def environment(extra = {})
    { "RAILS_ENV" => "test", "JOBGUARD_ENABLED" => "1", "JOBGUARD_ADAPTER" => nil }.merge(extra)
  end

  def capture(*command, env: {})
    Bundler.with_original_env { Open3.capture3(environment(env), *command, chdir: ROOT) }
  end

  def jobguard(*, env: {})
    out, err, status = capture("bundle", "exec", "jobguard", *, env: env)
    Outcome.new(status.exitstatus, nil, out, err)
  end

  def run(file, adapter:, env: {}, arguments: [])
    path = file.include?("/") ? file : "spec/jobguard/#{file}.rb"
    outcome = jobguard("run", "--adapter", adapter, "--file", path, "--format", "json", *arguments, env: env)
    outcome.report = JSON.parse(outcome.out) unless outcome.out.empty?
    outcome
  end

  def redis(database: 0)
    client = RedisClient.config(url: ENV.fetch("REDIS_URL", "redis://127.0.0.1:6399/0").sub(%r{/\d+\z}, "/#{database}")).new_client
    yield client
  ensure
    client&.close
  end

  def postgres(database = "jobguard_demo_test")
    connection = PG.connect(
      host: ENV.fetch("POSTGRES_HOST", "127.0.0.1"), port: ENV.fetch("POSTGRES_PORT", "5439"), user: "jobguard", password: "jobguard", dbname: database
    )
    yield connection
  ensure
    connection&.close
  end

  def processes
    JobGuard::Infrastructure::ProcessTable.pids.select do |pid|
      File.readlink("/proc/#{pid}/cwd") == ROOT && JobGuard::Infrastructure::ProcessTable.running?(pid)
    rescue SystemCallError
      false
    end
  end

  def leftovers
    runs = File.join(ROOT, "tmp/jobguard/runs")
    {
      processes: processes,
      run_directories: File.directory?(runs) ? Dir.children(runs) : [],
      redis_queues: redis { |client| client.call("KEYS", "queue:jobguard_*") },
      solid_queue_jobs: postgres("jobguard_demo_test_queue") { |db| db.exec("SELECT 1 FROM solid_queue_jobs WHERE queue_name LIKE 'jobguard%'").ntuples },
      good_jobs: postgres { |db| db.exec("SELECT 1 FROM good_jobs WHERE queue_name LIKE 'jobguard%'").ntuples }
    }
  end

  CLEAN = { processes: [], run_directories: [], redis_queues: [], solid_queue_jobs: 0, good_jobs: 0 }.freeze
end
