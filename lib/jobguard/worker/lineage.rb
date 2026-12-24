module JobGuard
  module Worker
    class Lineage
      BUSY = :jobguard_enqueuing

      def self.quietly
        previous = Thread.current[BUSY]
        Thread.current[BUSY] = true
        yield
      ensure
        Thread.current[BUSY] = previous
      end

      def initialize(runtime, queue:, follow: false, queue_record: nil)
        @runtime = runtime
        @queue = queue
        @follow = follow
        @queue_record = queue_record
      end

      def install(adapter_classes)
        adapter_classes.each do |name|
          adapter = Object.const_get(name) if Object.const_defined?(name)
          adapter&.prepend(interceptor(bulk: adapter.method_defined?(:enqueue_all)))
        end
      end

      def around(jobs)
        return yield if Thread.current[BUSY]

        begin
          Thread.current[BUSY] = true
          routes = jobs.map { |job| [job, job.queue_name, route(job)] }
          result = yield
          routes.each { |job, _, event| record(event, job.provider_job_id) if event }
          result
        ensure
          routes&.each { |job, requested, _| job.queue_name = requested }
          Thread.current[BUSY] = nil
        end
      end

      def native(job)
        return yield if Thread.current[BUSY] || @runtime.attempted?(job["jid"])

        event = child_event(job["jid"], job["class"], job["queue"], job.key?("at"))
        job["queue"] = @queue if @follow
        yield.tap { |pushed| record(event, pushed ? job["jid"] : nil) }
      end

      private

      def interceptor(bulk:)
        lineage = self
        Module.new do
          define_method(:enqueue) { |job| lineage.around([job]) { super(job) } }
          define_method(:enqueue_at) { |job, timestamp| lineage.around([job]) { super(job, timestamp) } }
          define_method(:enqueue_all) { |jobs| lineage.around(jobs) { super(jobs) } } if bulk
        end
      end

      def route(job)
        requested = job.queue_name
        if @runtime.attempted?(job.job_id)
          return if requested == @queue

          job.queue_name = @queue
          return ["retry_routed", { delivery_id: job.job_id, requested_queue: requested }]
        end

        job.queue_name = @queue if @follow
        child_event(job.job_id, job.class.name, requested, !job.scheduled_at.nil?)
      end

      def child_event(id, job_class, queue, scheduled)
        parent = @runtime.latest_attempt
        ["child_enqueued", {
          delivery_id: id, parent_delivery_id: parent&.delivery_id, parent_attempt_id: parent&.id,
          job_class: job_class, queue: queue, scheduled: scheduled
        }]
      end

      def record(event, backend_id)
        type, data = event
        return @runtime.journal.append("child_refused", **data) if backend_id.nil? && type == "child_enqueued"

        @runtime.journal.append(type, **data, backend_id: backend_id&.to_s)
        withdraw_on_rollback(data.fetch(:delivery_id)) if type == "child_enqueued"
      end

      def withdraw_on_rollback(id)
        @queue_record&.current_transaction&.after_rollback { @runtime.journal.append("child_withdrawn", delivery_id: id) }
      end
    end
  end
end
