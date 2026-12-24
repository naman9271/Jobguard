require "bundler"
require "etc"
require "fileutils"
require "json"
require "open3"

ROOT = File.expand_path("../examples/rails_demo", __dir__)
RUNS = Integer(ENV.fetch("RUNS", "30"))
ADAPTERS = ENV.fetch("ADAPTERS", "sidekiq,solid_queue,good_job").split(",")
CORE = %w[baseline duplicate_replay retry_after_failure].freeze
OUTPUT = File.expand_path(ENV.fetch("OUTPUT", "tmp/benchmark.json"), File.expand_path("..", __dir__))

def execute(adapter, file, only)
  environment = { "RAILS_ENV" => "test", "JOBGUARD_ENABLED" => "1" }
  command = ["bundle", "exec", "jobguard", "run", "--adapter", adapter, "--file", "spec/jobguard/#{file}.rb", "--only", only, "--format", "json"]
  out, err, = Bundler.with_original_env { Open3.capture3(environment, *command, chdir: ROOT) }
  raise "#{adapter} #{file} #{only} printed no report:\n#{err}" if out.empty?

  JSON.parse(out)["results"].select { |result| CORE.include?(result["scenario"]) }
end

def moment(result, event, pick = :first)
  result["timeline"].select { |item| item["event"] == event }.public_send(pick)&.fetch("at_ms")
end

def measure(result)
  ready = moment(result, "worker_ready")
  enqueued = moment(result, "enqueued")
  probed = moment(result, "probe_observed", :last)
  { boot: ready, first_pickup: moment(result, "attempt_started") - enqueued, cleanup: result["duration_ms"] - probed, total: result["duration_ms"] }
end

def percentile(values, share)
  values.sort[((values.size - 1) * share).round]
end

def summary(values)
  { median: percentile(values, 0.5), p95: percentile(values, 0.95), max: values.max }
end

EXPECTED = { %w[safe_scenarios baseline] => "passed", %w[safe_scenarios charge] => "passed", %w[unsafe_scenarios charge] => "failed" }.freeze

report = ADAPTERS.to_h do |adapter|
  samples = Hash.new { |hash, key| hash[key] = [] }
  surprises = []
  RUNS.times do |index|
    EXPECTED.each do |(file, only), expected|
      execute(adapter, file, only).each do |result|
        surprises << [index + 1, file, result["name"], result["status"], result["errors"] + result["violations"]] unless result["status"] == expected
        samples["#{file.delete_suffix("_scenarios")} #{result["scenario"]}"] << measure(result) if result["status"] == expected
      end
    end
    warn("#{adapter} #{index + 1}/#{RUNS} unexpected=#{surprises.size}")
  end
  rows = samples.transform_values do |measurements|
    timings = measurements.first.keys.to_h { |key| [key, summary(measurements.map { |item| item[key] })] }
    { samples: measurements.size, first_boot: measurements.first[:boot] }.merge(timings)
  end
  [adapter, { runs: RUNS, unexpected: surprises, scenarios: rows }]
end

FileUtils.mkdir_p(File.dirname(OUTPUT))
File.write(OUTPUT, JSON.pretty_generate(ruby: RUBY_VERSION, processors: Etc.nprocessors, adapters: report))
report.each do |adapter, data|
  puts "#{adapter}: #{data[:runs]} runs, #{data[:unexpected].size} unexpected results"
  data[:scenarios].each do |name, row|
    cells = %i[boot first_pickup cleanup total].map { |key| "#{key} #{row[key][:median]}/#{row[key][:p95]} ms" }
    puts "  #{name} (n=#{row[:samples]}): #{cells.join(", ")}"
  end
end
exit(report.values.all? { |data| data[:unexpected].empty? } ? 0 : 1)
