module EdgeCases
  class NativeAuditJob
    include Sidekiq::Job

    def perform(order_id)
      Order.find(order_id).update!(state: "paid")
      NativeChildJob.set(queue: "audit").perform_async({ "job_id" => jid })
    end
  end
end
