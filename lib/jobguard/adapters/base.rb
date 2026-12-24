module JobGuard
  module Adapters
    DeliveryHandle = Data.define(:ordinal, :id, :backend_id, :kind)

    Observation = Data.define(:state, :detail) do
      def self.of(state, detail = nil)
        new(state: state, detail: detail)
      end
    end

    STATES = %i[pending scheduled retrying running finished failed absent].freeze

    class Base
      def name
        raise NotImplementedError
      end

      def capabilities
        raise NotImplementedError
      end

      def verify_installed!
        raise NotImplementedError
      end

      def verify_backend_mode!(_target)
        raise NotImplementedError
      end

      def verify_target!(_target)
        raise NotImplementedError
      end

      def stores
        raise NotImplementedError
      end

      def worker_settings(_session)
        raise NotImplementedError
      end

      def run_worker(_runtime, _settings)
        raise NotImplementedError
      end

      def observe(_handle, _session)
        raise NotImplementedError
      end

      def cleanup!(_session)
        raise NotImplementedError
      end

      def recover!(_handle, _session)
        :manual_reenqueue
      end

      def preflight!(context)
        Infrastructure::Preflight.new(config: context.config, adapter: self).verify!(target: context.target)
        verify_target!(context.target)
      end

      def verify_worker!(runtime, settings)
        config = Configuration.new(allowed_hosts: settings.fetch("allowed_hosts"), owner: settings.fetch("owner")).finalize!
        preflight = Infrastructure::Preflight.new(config: config, adapter: self)
        preflight.verify_hosts!
        preflight.verify_ownership!
        moved = preflight.endpoints.reject { |role, fingerprint| settings.fetch("endpoints")[role] == fingerprint }.keys
        raise UnsafeEndpointError, "#{moved.join(", ")} is not the one the runner uses" if moved.any?

        follow_jobs(runtime, settings)
      rescue PreflightError => e
        runtime.journal.append("worker_rejected", worker_id: runtime.worker_id, message: Redactor.scrub(e.message))
        raise
      end

      ADAPTER_CLASSES = [].freeze

      def follow_jobs(runtime, settings)
        follow = settings.fetch("follow_children", false)
        Worker::Lineage.new(runtime, queue: settings.fetch("queue"), follow: follow, queue_record: queue_record)
                       .tap { |lineage| lineage.install(self.class::ADAPTER_CLASSES) }
      end

      def queue_record
        nil
      end

      def start_worker!(session)
        session.launch_worker
      end

      def wait_ready!(worker, session, deadline:)
        ready = deadline.wait_until(interval: session.config.poll_interval_seconds) do
          break false unless worker.leader_alive?

          session.journal.events("worker_ready").any? { |event| event["worker_id"] == worker.id }
        end
        return worker if ready

        rejection = session.journal.events("worker_rejected").find { |event| event["worker_id"] == worker.id }
        raise PreflightError, "the worker process refused to start: #{rejection["message"]}" if rejection

        reason = worker.leader_alive? ? "did not report ready within #{deadline.seconds}s" : "exited during boot (#{exit_reason(worker)})"
        raise WorkerBootError, "#{name} worker #{worker.id} #{reason}#{session.log_excerpt(worker)}"
      end

      def stop_worker!(worker, session, mode:, deadline:)
        case mode
        when :graceful then session.supervisor.stop(worker, deadline: deadline)
        when :signal_only then session.supervisor.signal(worker, :TERM)
        else raise ArgumentError, "unknown stop mode #{mode.inspect}"
        end
      end

      def enqueue!(target, session, ordinal:)
        id, backend_id = target.enqueue(session.requested_queue)
        DeliveryHandle.new(ordinal: ordinal, id: id, backend_id: backend_id, kind: target.kind)
      end

      def real_worker?
        true
      end

      def requires_store?
        true
      end

      def queue_store
        raise NotImplementedError
      end

      def topology
        nil
      end

      def version
        capabilities.version
      end

      def edition
        capabilities.edition
      end

      private

      def exit_reason(worker)
        status = worker.status
        return "status unknown" unless status.is_a?(Process::Status)

        status.signaled? ? "signal #{status.termsig}" : "exit status #{status.exitstatus}"
      end

      def verify_minimum!(gem_name, current, minimum)
        return if Gem::Version.new(current) >= Gem::Version.new(minimum)

        raise PreflightError, "#{gem_name} #{current} is older than #{minimum}, the oldest version this adapter works with"
      end

      def configured_adapter(target)
        (target&.kind == :active_job ? target.job_class : ::ActiveJob::Base).queue_adapter
      end

      def configured_adapter_class(target)
        configured_adapter(target).class.name.to_s
      end

      def verify_active_job_adapter!(target, expected, label)
        return if target && target.kind != :active_job

        found = configured_adapter_class(target)
        return if expected.include?(found)

        raise PreflightError,
              "Active Job is using #{found}, not #{label}. Test, inline and async adapters cannot prove anything about a real worker; " \
              "set config.active_job.queue_adapter for this run (JOBGUARD_ADAPTER holds the requested name; the command line sets it from --adapter)"
      end
    end
  end
end
