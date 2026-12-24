require "fileutils"
require "json"

module JobGuard
  class Cleanup
    Outcome = Data.define(:run_id, :action, :detail)

    OWNED = %w[enqueued child_enqueued child_refused].freeze
    ACTIVE = "its runner is still active, or ran on another machine or before a restart less than #{2 * Configuration::MAX_DURATION / 3600} hours ago".freeze

    def initialize(config)
      @config = config
      @root = File.join(config.artifacts_path, "runs")
    end

    def call
      return [] unless File.directory?(@root)

      Dir.children(@root).grep(Runner::RUN_ID).sort.map { |run_id| recover(run_id) }
    end

    private

    def recover(run_id)
      directory = File.join(@root, run_id)
      return Outcome.new(run_id: run_id, action: :skipped, detail: "not a plain directory") if File.symlink?(directory) || !File.directory?(directory)

      manifest = read_manifest(directory)
      unless manifest.is_a?(Hash) && manifest["run_id"] == run_id
        return Outcome.new(run_id: run_id, action: :skipped, detail: "its manifest is missing or belongs to another run")
      end
      return Outcome.new(run_id: run_id, action: :skipped, detail: ACTIVE) if runner_active?(manifest, run_id)

      stopped = stop_workers(run_id)
      return Outcome.new(run_id: run_id, action: :failed, detail: "some worker processes survived") if owned_processes(run_id).any?

      queues = release_queues(manifest, directory)
      FileUtils.remove_entry(directory)
      Outcome.new(run_id: run_id, action: :cleaned, detail: "stopped #{stopped} process(es), cleared #{queues} queue(s)")
    rescue StandardError => e
      Outcome.new(run_id: run_id, action: :failed, detail: Redactor.scrub("#{e.class}: #{e.message}"))
    end

    def read_manifest(directory)
      JSON.parse(File.read(File.join(directory, Infrastructure::ResourceManifest::FILE_NAME)))
    rescue Errno::ENOENT, JSON::ParserError
      nil
    end

    def runner_active?(manifest, run_id)
      return true if Infrastructure::RunLock.held?(File.join(@root, run_id))
      return false if manifest["machine"] == Infrastructure::RunLock.machine

      started = Time.utc(*run_id[0, 14].scan(/\A(\d{4})(\d\d)(\d\d)(\d\d)(\d\d)(\d\d)/).first.map(&:to_i))
      Time.now.utc - started < Configuration::MAX_DURATION * 2
    end

    def owned_processes(run_id)
      handle = File.join(File.realpath(@root), run_id, Infrastructure::ResourceManifest::WORKER_HANDLE)
      Infrastructure::ProcessTable.with_environment("JOBGUARD_RUN_ID", run_id) | Infrastructure::ProcessTable.holding(handle)
    end

    def stop_workers(run_id)
      pids = owned_processes(run_id)
      signal(pids, :TERM)
      Deadline.after(10, label: "worker cleanup").wait_until(interval: 0.1) { owned_processes(run_id).empty? }
      signal(owned_processes(run_id), :KILL)
      Deadline.after(5, label: "worker cleanup").wait_until(interval: 0.1) { owned_processes(run_id).empty? }
      pids.size
    end

    def signal(pids, name)
      pids.each do |pid|
        Process.kill(name, pid)
      rescue Errno::ESRCH
        nil
      end
    end

    def release_queues(manifest, directory)
      queues = manifest.fetch("resources", []).select { |item| item["type"] == "queue" && item["released_at"].nil? }.map { |item| item["id"] }
      queues = queues.select { |name| name.include?("jobguard_#{manifest["run_id"].delete("-")}") }
      return 0 if queues.empty?

      adapter = Adapters.fetch(manifest.fetch("adapter"))
      adapter.verify_installed!
      preflight = Infrastructure::Preflight.new(config: @config, adapter: adapter)
      preflight.verify_hosts!
      preflight.verify_ownership!
      deliveries = recorded_deliveries(manifest["run_id"], directory)
      queues.each { |name| adapter.cleanup!(QueueScope.new(name, deliveries)) }
      queues.size
    end

    def recorded_deliveries(run_id, directory)
      path = File.join(directory, "journal.jsonl")
      return [] unless File.file?(path)

      events = Infrastructure::EventJournal.new(path, run_id: run_id, source: "cleanup").events
      events.select { |event| OWNED.include?(event.type) }.map { |event| event["delivery_id"] }.uniq.map { |id| Delivery.new(id) }
    end

    QueueScope = Data.define(:queue_name, :deliveries) do
      def owned_jobs
        deliveries
      end
    end
    Delivery = Data.define(:id)
  end
end
