require "json"
require "tmpdir"
require "securerandom"

module JobGuard
  class Comparison
    DIFFERENCES = {
      "status" => ->(result) { result["status"] },
      "job outcome" => ->(result) { result["job_outcome"] },
      "attempts" => ->(result) { result.dig("evidence", "attempts_observed") },
      "retry mechanism" => ->(result) { result.dig("evidence", "facts", "retry_mechanism") },
      "recovery" => ->(result) { result.dig("evidence", "facts", "recovery") },
      "queue topology" => ->(result) { result.dig("evidence", "facts", "queue_topology") },
      "invariants held" => ->(result) { result.fetch("assertions", []).map { |item| item["passed"] } }
    }.freeze

    TEARDOWN_SECONDS = 60

    Run = Data.define(:adapter, :exit_code, :results, :error)

    attr_reader :runs, :adapters, :project_arguments

    def initialize(adapters:, arguments:, command:, chdir:, timeout:, project_arguments: [])
      raise ConfigurationError, "compare needs at least two different adapters" if adapters.uniq.size < 2

      @adapters = adapters.uniq
      @arguments = arguments
      @command = command
      @chdir = chdir
      @timeout = timeout
      @project_arguments = project_arguments
    end

    def call
      @runs = @adapters.map { |adapter| boot(adapter) }
      self
    end

    def query(adapter, *arguments)
      Dir.mktmpdir("jobguard-compare") do |directory|
        output = File.join(directory, "answer.json")
        status = spawn_and_wait(adapter, [*arguments, "--adapter", adapter, "--format", "json"], output)
        JSON.parse(File.read(output)) if status&.success?
      end
    rescue JSON::ParserError
      nil
    end

    def exit_code
      Status.combine(@runs.map(&:exit_code))
    end

    def to_h
      {
        "schema_version" => 1, "jobguard_version" => VERSION, "exit_code" => exit_code,
        "adapters" => @runs.map { |run| { "name" => run.adapter, "exit_code" => run.exit_code, "error" => run.error, "results" => run.results } },
        "scenarios" => names.map { |name| scenario(name) }
      }
    end

    def render(format)
      return "#{JSON.pretty_generate(to_h)}\n" if format == "json"

      "#{text_lines.join("\n")}\n"
    end

    private

    def boot(adapter)
      Dir.mktmpdir("jobguard-compare") do |directory|
        output = File.join(directory, "report.json")
        status = spawn_and_wait(adapter, ["run", *@arguments, "--adapter", adapter, "--format", "json", "--output", output], File::NULL)
        document = File.file?(output) ? JSON.parse(File.read(output)) : nil
        next Run.new(adapter: adapter, exit_code: 2, results: [], error: "the run produced no report; run it alone to see why") unless status && document

        code = Status::EXIT_PRECEDENCE.include?(status.exitstatus) ? status.exitstatus : 2
        Run.new(adapter: adapter, exit_code: code, results: document.fetch("results"), error: nil)
      end
    end

    def spawn_and_wait(adapter, arguments, output)
      program, *rest = @command + arguments
      pid = Process.spawn({ "JOBGUARD_ADAPTER" => adapter }, [program, program], *rest, chdir: @chdir, in: File::NULL, out: output, err: File::NULL)
      wait(pid)
    end

    def wait(pid)
      status = reap(pid, @timeout)
      stop(pid) unless status
      status
    rescue SignalException
      stop(pid)
      raise
    end

    def reap(pid, seconds)
      Deadline.after(seconds, label: "comparison run").wait_until(interval: 0.1) { Process.wait2(pid, Process::WNOHANG)&.last }
    end

    def stop(pid)
      Process.kill(:INT, pid)
      return if reap(pid, TEARDOWN_SECONDS)

      Process.kill(:KILL, pid)
      Process.wait(pid)
    end

    def names
      @runs.flat_map { |run| run.results.map { |result| result["name"] } }.uniq
    end

    def scenario(name)
      by_adapter = @runs.to_h { |run| [run.adapter, run.results.find { |result| result["name"] == name }] }
      differences = DIFFERENCES.filter_map do |label, reader|
        values = by_adapter.transform_values { |result| result && reader.call(result) }
        { "field" => label, "values" => values } if values.values.uniq.size > 1
      end
      {
        "name" => name,
        "statuses" => by_adapter.transform_values { |result| result ? result["status"] : "missing" },
        "differences" => differences,
        "unsupported" => by_adapter.filter_map { |adapter, result| adapter if result && result["status"] == "unsupported" }
      }
    end

    def text_lines
      lines = ["JobGuard #{VERSION} | comparing #{@adapters.join(", ")}", ""]
      @runs.each { |run| lines << "#{run.adapter}: #{run_summary(run)}" }
      names.each do |name|
        entry = scenario(name)
        lines.push("", Redactor.scrub(name))
        entry["statuses"].each { |adapter, status| lines << "  #{adapter.ljust(12)} #{status.tr("_", " ")}" }
        lines.concat(entry["differences"].map { |item| "  differs in #{item["field"]}: #{format_values(item["values"])}" })
        lines << "  no observed differences" if entry["differences"].empty?
      end
      lines.push("", "Matching results do not mean the backends give the same guarantees.")
    end

    def run_summary(run)
      return run.error if run.error

      version = run.results.first&.dig("adapter", "version")
      ["version #{version || "unknown"}", "exit code #{run.exit_code}"].join(", ")
    end

    def format_values(values)
      values.map { |adapter, value| "#{adapter}=#{Array(value).join("/").then { |text| text.empty? ? "none" : text }}" }.join(", ")
    end
  end
end
