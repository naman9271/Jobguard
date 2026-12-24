require "json"
require "time"

module JobGuard
  module Faults
    Fault = Data.define(:id, :type, :checkpoint, :job_class, :limit, :attempt, :error_class, :parties, :hold_seconds, :expires_at, :seconds) do
      def initialize(seconds: nil, **)
        super
      end

      def applies_to?(checkpoint_name, attempt, now: Time.now)
        return false unless checkpoint == checkpoint_name.to_s
        return false if job_class && (attempt.nil? || attempt.job_class != job_class)
        return false if self.attempt && attempt&.execution != self.attempt

        now < Time.iso8601(expires_at)
      end

      def hold?
        %w[terminate_worker kill_worker].include?(type)
      end
    end

    class Plan
      TYPES = %i[raise_once raise_times raise_always delay barrier terminate_worker kill_worker].freeze
      TRANSACTION_CHECKPOINTS = %w[before_transaction before_commit after_commit].freeze
      REQUEST_CHECKPOINTS = %w[before_request after_response].freeze
      AUTOMATIC_CHECKPOINTS = (TRANSACTION_CHECKPOINTS + REQUEST_CHECKPOINTS).freeze
      BUILT_IN_CHECKPOINTS = (%w[before_perform after_perform] + AUTOMATIC_CHECKPOINTS).freeze
      CHECKPOINT_FORMAT = /\A[a-z][a-z0-9_]{0,63}\z/

      attr_reader :run_id, :directory, :faults

      def self.load(path)
        data = JSON.parse(File.read(path))
        faults = data.fetch("faults").map { |attributes| Fault.new(**attributes.transform_keys(&:to_sym)) }
        new(run_id: data.fetch("run_id"), directory: File.dirname(path), faults: faults)
      end

      def self.checkpoint_name!(name)
        text = name.to_s
        return text if text.match?(CHECKPOINT_FORMAT)

        raise DefinitionError, "checkpoint names use lowercase letters, digits and underscores, got #{name.inspect}"
      end

      def initialize(run_id:, directory:, faults: [])
        @run_id = run_id
        @directory = directory
        @faults = faults
      end

      def write(path)
        Infrastructure::AtomicFile.write(path, JSON.pretty_generate("run_id" => run_id, "faults" => faults.map(&:to_h)))
      end

      def for(checkpoint, attempt)
        faults.select { |fault| fault.applies_to?(checkpoint, attempt) }
      end

      def targets?(checkpoint)
        faults.any? { |fault| fault.checkpoint == checkpoint.to_s }
      end

      def claim(fault)
        return true if fault.limit.nil?

        fault.limit.times.any? { |slot| create_exclusively("#{fault.id}.claim.#{slot}") }
      end

      def arrive(fault)
        fault.parties.times.any? { |slot| create_exclusively("#{fault.id}.arrival.#{slot}") }
      end

      def everyone_arrived?(fault)
        fault.parties.times.all? { |slot| File.exist?(marker("#{fault.id}.arrival.#{slot}")) }
      end

      def release(fault)
        create_exclusively("#{fault.id}.released")
      end

      def released?(fault)
        File.exist?(marker("#{fault.id}.released"))
      end

      private

      def create_exclusively(name)
        File.open(marker(name), File::WRONLY | File::CREAT | File::EXCL, 0o600) { true }
      rescue Errno::EEXIST
        false
      end

      def marker(name)
        File.join(directory, name)
      end
    end
  end
end
