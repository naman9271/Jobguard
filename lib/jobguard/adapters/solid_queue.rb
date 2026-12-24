require "json"

module JobGuard
  module Adapters
    class SolidQueue < Base
      MINIMUM_VERSION = "1.1.0".freeze
      TESTED_VERSIONS = %w[1.1.5 1.7.2].freeze
      ADAPTER_CLASSES = %w[ActiveJob::QueueAdapters::SolidQueueAdapter].freeze

      def name
        "solid_queue"
      end

      def capabilities
        verify_installed!
        @capabilities ||= Capabilities.new(
          adapter: :solid_queue, version: ::SolidQueue::VERSION, tested_versions: TESTED_VERSIONS,
          features: { native_jobs: false, automatic_recovery_after_kill: false }
        ) do |entry|
          entry.support(:baseline, :duplicate_replay, :retry_after_failure, :retry_exhaustion, :dependency_failure, :fault_injection, :workflow)
          entry.support(:concurrent_replay, note: "limits_concurrency on the job can prevent overlap, which reports inconclusive")
          entry.support(:transaction_commit, :transaction_rollback, note: "depends on queue database topology and enqueue_after_transaction_commit")
          entry.support(:worker_interrupt, note: "claimed jobs are released when the worker deregisters")
          entry.support(:hard_kill, note: "the job is marked failed and is not retried automatically")
        end
      end

      def verify_installed!
        require "solid_queue"
        verify_minimum!("solid_queue", ::SolidQueue::VERSION, MINIMUM_VERSION)
        "solid_queue #{::SolidQueue::VERSION}"
      rescue LoadError
        raise PreflightError, "the solid_queue gem is not available in this bundle"
      end

      def verify_backend_mode!(target)
        verify_active_job_adapter!(target, ADAPTER_CLASSES, "Solid Queue")
        raise PreflightError, "the Solid Queue tables are missing; run bin/rails db:prepare for the test environment" unless ::SolidQueue::Job.table_exists?

        "real Solid Queue tables (#{topology} database)"
      end

      def verify_target!(target)
        raise UnsupportedError, "Solid Queue only runs Active Job classes" unless target.kind == :active_job
      end

      def stores
        []
      end

      def queue_store
        ::SolidQueue::Record.connection_db_config.adapter.to_s
      end

      def queue_record
        ::SolidQueue::Record
      end

      def topology
        same = ::SolidQueue::Record.connection_db_config.database == ::ActiveRecord::Base.connection_db_config.database
        same ? "shared" : "separate"
      end

      def worker_settings(session)
        {
          "queue" => session.queue_name, "concurrency" => session.worker_concurrency,
          "shutdown_timeout" => session.config.shutdown_timeout_seconds
        }
      end

      def run_worker(runtime, settings)
        ENV["SOLID_QUEUE_SUPERVISOR_MODE"] = "fork"
        ENV["SOLID_QUEUE_SKIP_RECURRING"] = "true"
        ENV.delete("SOLID_QUEUE_ONLY_RECURRING")
        require File.join(settings.fetch("app_root"), "config/environment")
        verify_worker!(runtime, settings)
        require "solid_queue/cli"
        ::SolidQueue.shutdown_timeout = settings.fetch("shutdown_timeout")
        ::SolidQueue.on_worker_start { runtime.ready!(pid: Process.pid) }
        ::SolidQueue::Cli.start(["start", "--config_file", write_config(settings)])
      end

      def observe(handle, _session)
        job = ::SolidQueue::Job.where(active_job_id: handle.id).order(:id).last
        return Observation.of(:absent) unless job
        return Observation.of(:finished) if job.finished?
        return Observation.of(:failed, "failed execution") if job.failed?
        return Observation.of(:running) if job.claimed?
        return Observation.of(:pending) if job.ready?

        Observation.of(job.scheduled_at&.future? ? :scheduled : :pending)
      end

      def recover!(handle, _session)
        job = ::SolidQueue::Job.where(active_job_id: handle.id).order(:id).last
        return :manual_reenqueue unless job&.failed?

        job.retry
        "solid queue failed job retry"
      end

      def cleanup!(session)
        ::SolidQueue::Job.where(queue_name: session.queue_name).or(::SolidQueue::Job.where(active_job_id: session.owned_jobs.map(&:id))).find_each(&:destroy!)
      end

      private

      def write_config(settings)
        path = File.join(ENV.fetch("JOBGUARD_RUN_DIR"), "solid_queue_#{Process.pid}.yml")
        config = {
          "workers" => [{ "queues" => [settings.fetch("queue")], "threads" => settings.fetch("concurrency"), "processes" => 1, "polling_interval" => 0.1 }],
          "dispatchers" => [{ "polling_interval" => 0.2, "batch_size" => 50 }]
        }
        Infrastructure::AtomicFile.write(path, "#{JSON.generate(config)}\n")
      end
    end
  end
end
