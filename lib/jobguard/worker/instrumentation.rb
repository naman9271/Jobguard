require "active_support"
require "active_support/lazy_load_hooks"
require "active_support/notifications"

module JobGuard
  module Worker
    module Instrumentation
      NOTIFICATIONS = {
        "enqueue_retry.active_job" => "retry_observed",
        "retry_stopped.active_job" => "retry_stopped",
        "discard.active_job" => "job_discarded"
      }.freeze

      def self.install(runtime)
        install_active_job_callback(runtime)
        subscribe(runtime)
      end

      def self.install_active_job_callback(runtime)
        ActiveSupport.on_load(:active_job) do
          around_perform do |job, block|
            runtime.track(
              delivery_id: job.job_id, job_class: job.class.name,
              execution: job.executions, backend_id: job.provider_job_id&.to_s
            ) { block.call }
          end
        end
      end

      def self.subscribe(runtime)
        NOTIFICATIONS.each do |notification, event|
          ActiveSupport::Notifications.subscribe(notification) do |*, payload|
            runtime.journal.append(
              event, delivery_id: payload[:job].job_id, mechanism: "active_job",
                     error_class: payload[:error]&.class&.name, wait: payload[:wait]&.to_f
            )
          end
        end
        ActiveSupport::Notifications.subscribe("perform.active_job") do |*, payload|
          runtime.performed(payload[:job].job_id, payload[:exception_object])
        end
      end
    end
  end
end
