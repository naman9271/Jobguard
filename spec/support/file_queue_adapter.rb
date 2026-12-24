require "json"
require "fileutils"
require "active_job"

module FileQueue
  class << self
    attr_accessor :directory

    def root
      directory || ENV.fetch("FILE_QUEUE_DIR")
    end

    def push(state, data)
      FileUtils.mkdir_p(File.join(root, state))
      path = File.join(root, state, "#{Process.clock_gettime(Process::CLOCK_REALTIME, :nanosecond)}-#{data["job_id"]}.json")
      File.write("#{path}.tmp", JSON.generate(data))
      File.rename("#{path}.tmp", path)
    end

    def list(state)
      Dir[File.join(root, state, "*.json")]
    end

    def include?(state, id)
      list(state).any? { |path| path.end_with?("-#{id}.json") }
    end
  end

  class Backend < ActiveJob::QueueAdapters::AbstractAdapter
    def enqueue(job)
      FileQueue.push("ready", job.serialize)
    end

    def enqueue_at(job, timestamp)
      FileQueue.push("scheduled", job.serialize.merge("run_at" => timestamp))
    end
  end
end

ActiveJob::Base.queue_adapter = FileQueue::Backend.new
ActiveJob::Base.logger = Logger.new(IO::NULL)

class FileQueueJob < ActiveJob::Base
  def self.effect(name)
    File.open(File.join(FileQueue.root, "effects.log"), "a") { |file| file.puts(name) }
  end

  def self.effects(name)
    path = File.join(FileQueue.root, "effects.log")
    File.exist?(path) ? File.readlines(path, chomp: true).count(name) : 0
  end
end

class EffectJob < FileQueueJob
  retry_on JobGuard::InjectedFault, wait: 0.05.seconds, attempts: 3

  def perform(name)
    self.class.effect(name)
    JobGuard.checkpoint(:after_effect)
  end
end

class OnceJob < FileQueueJob
  retry_on JobGuard::InjectedFault, wait: 0.05.seconds, attempts: 3

  def perform(name)
    self.class.effect(name) if self.class.effects(name).zero?
    JobGuard.checkpoint(:after_effect)
  end
end

class BrokenJob < FileQueueJob
  def perform(name)
    self.class.effect(name)
    JobGuard.checkpoint(:after_effect)
    raise ArgumentError, "secret customer data" if name.start_with?("raise")
  end
end

class ChainedJob < FileQueueJob
  retry_on ArgumentError, JobGuard::InjectedFault, wait: 0.05.seconds, attempts: 2

  def perform(name)
    raise ArgumentError if executions == 1

    self.class.effect(name)
  end
end

class DiscardingJob < FileQueueJob
  discard_on ArgumentError

  def perform(_name)
    raise ArgumentError, "nope"
  end
end

class SwallowingJob < FileQueueJob
  def perform(name)
    JobGuard.checkpoint(:inside)
  rescue StandardError
    self.class.effect(name)
  end
end

class LockedJob < FileQueueJob
  def perform(name)
    File.open(File.join(FileQueue.root, "lock"), File::CREAT | File::RDWR) do |file|
      file.flock(File::LOCK_EX)
      JobGuard.checkpoint(:inside_lock)
      self.class.effect(name)
    end
  end
end

class HttpJob < FileQueueJob
  retry_on StandardError, wait: 0.05.seconds, attempts: 5

  def perform(key)
    require "net/http"
    uri = URI(ENV.fetch("DEPENDENCY_URL"))
    response = Net::HTTP.start(uri.host, uri.port, read_timeout: 1, max_retries: 0) do |http|
      http.post("/pay?token=secret", "{}", "Idempotency-Key" => key)
    end
    raise "status #{response.code}" unless response.is_a?(Net::HTTPSuccess)
  end
end

class ImpatientHttpJob < FileQueueJob
  def perform(key)
    require "net/http"
    uri = URI(ENV.fetch("DEPENDENCY_URL"))
    2.times { Net::HTTP.start(uri.host, uri.port, max_retries: 0) { |http| http.post("/pay", "{}", "Idempotency-Key" => key) } }
  end
end

class ChattyJob < FileQueueJob
  retry_on JobGuard::InjectedFault, wait: 0.05.seconds, attempts: 3

  def perform(name)
    250.times { JobGuard.checkpoint(:row) }
    Enumerator.new { |rows| rows << JobGuard.checkpoint(:last_row) }.next
    self.class.effect(name)
  end
end

class HangingJob < FileQueueJob
  def perform(_name)
    sleep
  end
end

class FileQueueAdapter < JobGuard::Adapters::Base
  class << self
    attr_accessor :cleaned, :extra_stores
  end

  def name
    "file_queue"
  end

  def capabilities
    @capabilities ||= JobGuard::Capabilities.new(adapter: :file_queue, version: "1.0") do |entry|
      entry.support(*(JobGuard::Scenarios.ids - %i[transaction_commit transaction_rollback]))
      entry.reject(:transaction_commit, :transaction_rollback, note: "files know nothing about transactions")
    end
  end

  def verify_installed! = "file queue"

  def verify_backend_mode!(target)
    verify_active_job_adapter!(target, ["FileQueue::Backend"], "the file queue")
  end

  def verify_target!(_target); end

  def stores = self.class.extra_stores.to_a

  def requires_store? = false

  def queue_store = "files"

  def worker_settings(session)
    { "queue" => session.queue_name, "ignore_term" => ENV.key?("FILE_QUEUE_IGNORE_TERM") }
  end

  def observe(handle, _session)
    return observation(:pending) if FileQueue.include?("ready", handle.id)
    return observation(:scheduled) if FileQueue.include?("scheduled", handle.id)
    return observation(:running) if FileQueue.include?("running", handle.id) && !ENV.key?("FILE_QUEUE_LOSES_JOBS")
    return observation(:failed) if FileQueue.include?("failed", handle.id)

    observation(:absent)
  end

  def cleanup!(session)
    raise JobGuard::CleanupError, "disk on fire" if ENV.key?("FILE_QUEUE_BREAK_CLEANUP")

    self.class.cleaned = session.deliveries.map(&:id)

    %w[ready scheduled running failed].each { |state| FileUtils.rm_f(FileQueue.list(state)) }
  end

  def run_worker(runtime, settings)
    exit!(7) if ENV["FILE_QUEUE_BOOT"] == "crash"
    trap(:TERM) { @stopping = true unless settings["ignore_term"] }
    spawn("sleep", "300") if ENV.key?("FILE_QUEUE_CHILD")
    sleep if ENV["FILE_QUEUE_BOOT"] == "hang"
    runtime.ready!(pid: Process.pid)
    work until @stopping
  end

  private

  def observation(state)
    JobGuard::Adapters::Observation.of(state)
  end

  def work
    promote
    path = FileQueue.list("ready").min
    return sleep(0.01) unless path

    claimed = path.sub("/ready/", "/running/")
    FileUtils.mkdir_p(File.dirname(claimed))
    File.rename(path, claimed)
    runner = Thread.new { execute(claimed) }
    runner.report_on_exception = false
    sleep(0.01) while runner.alive? && !@stopping
    exit!(0) if @stopping && ENV.key?("FILE_QUEUE_ABANDONS")
    return if runner.join(@stopping ? 0.3 : nil)

    runner.kill.join
    File.rename(claimed, path)
  rescue Errno::ENOENT
    nil
  end

  def execute(path)
    data = JSON.parse(File.read(path))
    begin
      ActiveJob::Base.execute(data)
    rescue StandardError
      FileQueue.push("failed", data)
    end
    FileUtils.rm_f(path)
  end

  def promote
    FileQueue.list("scheduled").each do |path|
      data = JSON.parse(File.read(path))
      next if data["run_at"] > Time.now.to_f

      FileQueue.push("ready", data.except("run_at"))
      File.delete(path)
    end
  rescue Errno::ENOENT
    nil
  end
end

JobGuard::Adapters.register(:file_queue, library: File.expand_path(__FILE__)) { FileQueueAdapter }
