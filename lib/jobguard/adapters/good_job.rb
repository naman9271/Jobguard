module JobGuard
  module Adapters
    class GoodJob < Base
      MINIMUM_VERSION = "4.0.0".freeze
      TESTED_VERSIONS = %w[4.0.3 4.24.3].freeze
      ADAPTER_CLASSES = %w[GoodJob::Adapter ActiveJob::QueueAdapters::GoodJobAdapter].freeze

      def name
        "good_job"
      end

      def capabilities
        verify_installed!
        @capabilities ||= Capabilities.new(
          adapter: :good_job, version: ::GoodJob::VERSION, tested_versions: TESTED_VERSIONS,
          features: { native_jobs: false, automatic_recovery_after_kill: true }
        ) do |entry|
          entry.support(:baseline, :duplicate_replay, :retry_after_failure, :retry_exhaustion, :dependency_failure, :fault_injection, :workflow)
          entry.support(:concurrent_replay, note: "concurrency controls on the job can prevent overlap, which reports inconclusive")
          entry.support(:transaction_commit, :transaction_rollback, note: "jobs live in the application database and follow its transactions")
          entry.support(:worker_interrupt, note: "an unfinished job is unlocked on shutdown and picked up again")
          entry.support(:hard_kill, note: "another worker reruns the job once GoodJob notices the dead process, which can take over 30 seconds")
        end
      end

      def verify_installed!
        require "good_job"
        verify_minimum!("good_job", ::GoodJob::VERSION, MINIMUM_VERSION)
        "good_job #{::GoodJob::VERSION}"
      rescue LoadError
        raise PreflightError, "the good_job gem is not available in this bundle"
      end

      def verify_backend_mode!(target)
        verify_active_job_adapter!(target, ADAPTER_CLASSES, "GoodJob")
        adapter = configured_adapter(target)
        unless adapter.execute_externally?
          raise PreflightError,
                "GoodJob is not in external execution mode, so jobs would run inside this process. Set config.good_job.execution_mode = :external"
        end
        raise PreflightError, "the GoodJob tables are missing; run its migrations for the test environment" unless ::GoodJob::Job.table_exists?

        "external execution"
      end

      def verify_target!(target)
        raise UnsupportedError, "GoodJob only runs Active Job classes" unless target.kind == :active_job
      end

      def stores
        []
      end

      def queue_store
        "postgresql"
      end

      def queue_record
        ::GoodJob::Job
      end

      def topology
        same = ::GoodJob::Job.connection_db_config.database == ::ActiveRecord::Base.connection_db_config.database
        same ? "shared" : "separate"
      end

      def worker_settings(session)
        {
          "queue" => session.queue_name, "concurrency" => session.worker_concurrency,
          "shutdown_timeout" => session.config.shutdown_timeout_seconds.ceil
        }
      end

      def run_worker(runtime, settings)
        require File.join(settings.fetch("app_root"), "config/environment")
        verify_worker!(runtime, settings)
        require "good_job/cli"
        announce_when_started(runtime)
        ::GoodJob::CLI.start(
          [
            "start", "--queues=#{settings.fetch("queue")}:#{settings.fetch("concurrency")}", "--poll-interval=1",
            "--shutdown-timeout=#{settings.fetch("shutdown_timeout")}", "--no-enable-cron"
          ]
        )
      end

      def observe(handle, _session)
        job = ::GoodJob::Job.find_by(active_job_id: handle.id)
        return Observation.of(:absent) unless job

        case job.status
        when :succeeded then Observation.of(:finished)
        when :discarded then job.error_event.to_s == "handled" ? Observation.of(:finished) : Observation.of(:failed, "discarded with an error")
        when :running then Observation.of(:running)
        when :scheduled then Observation.of(:scheduled)
        when :retried then Observation.of(:retrying, "active_job")
        else Observation.of(:pending)
        end
      end

      def recover!(handle, _session)
        job = ::GoodJob::Job.find_by(active_job_id: handle.id)
        return :manual_reenqueue unless job&.status == :discarded

        job.retry_job
        "good job discarded retry"
      end

      def cleanup!(session)
        ::GoodJob::Job.where(queue_name: session.queue_name).or(::GoodJob::Job.where(active_job_id: session.owned_jobs.map(&:id))).find_each(&:destroy!)
      end

      private

      def announce_when_started(runtime)
        health = ::GoodJob::ProbeServer.default_app
        Thread.new do
          sleep(0.05) until health.call("PATH_INFO" => "/status/started", "SCRIPT_NAME" => "", "REQUEST_METHOD" => "GET").first == 200
          runtime.ready!(pid: Process.pid)
        end
      end
    end
  end
end
