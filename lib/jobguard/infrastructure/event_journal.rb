require "json"
require "time"

module JobGuard
  module Infrastructure
    class EventJournal
      MAX_BYTES = 4 * 1024 * 1024

      TYPES = %w[
        worker_ready enqueued attempt_started checkpoint_reached fault_triggered hold_released hold_expired
        barrier_arrived barrier_released barrier_timeout attempt_failed attempt_finished attempt_interrupted
        retry_observed retry_stopped job_discarded worker_rejected worker_signaled worker_stopped worker_killed
        transaction_opened transaction_committed transaction_rolled_back manual_recovery dependency_request
        probe_observed cleanup_completed
      ].freeze

      Event = Data.define(:index, :type, :at, :pid, :source, :data) do
        def [](key)
          data[key.to_s]
        end
      end

      attr_reader :path, :run_id

      def self.create(path, run_id:)
        File.open(path, File::WRONLY | File::CREAT | File::EXCL, 0o600) { nil }
        new(path, run_id: run_id, source: "runner")
      end

      def initialize(path, run_id:, source:)
        @path = path
        @run_id = run_id
        @source = source
      end

      def append(type, **data)
        raise ArgumentError, "unknown journal event #{type.inspect}" unless TYPES.include?(type)

        record = { "run_id" => run_id, "type" => type, "at" => Time.now.utc.iso8601(6), "pid" => Process.pid, "source" => @source }
        line = "#{JSON.generate(record.merge(data.transform_keys(&:to_s)))}\n"
        File.open(path, File::RDWR | File::APPEND) do |file|
          file.flock(File::LOCK_EX)
          next if file.size >= MAX_BYTES

          file.syswrite(torn_tail?(file) ? "\n#{line}" : line)
        end
        nil
      end

      def verify_size!
        return if File.size(path) < MAX_BYTES

        raise JournalLimitError, "the run recorded too many events; move checkpoints out of loops that run thousands of times"
      end

      def events(type = nil)
        parsed = File.foreach(path, encoding: Encoding::UTF_8).with_index.filter_map { |line, index| parse(line, index) }
        type ? parsed.select { |event| event.type == type } : parsed
      end

      private

      def torn_tail?(file)
        size = file.size
        return false if size.zero?

        file.pread(1, size - 1) != "\n"
      end

      def parse(line, index)
        record = JSON.parse(line)
        return unless record.is_a?(Hash) && record["run_id"] == run_id

        Event.new(
          index: index,
          type: record.delete("type"),
          at: record.delete("at"),
          pid: record.delete("pid"),
          source: record.delete("source"),
          data: record.except("run_id")
        )
      rescue JSON::ParserError
        nil
      end
    end
  end
end
