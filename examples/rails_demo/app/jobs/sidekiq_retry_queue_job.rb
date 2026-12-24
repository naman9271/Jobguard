class SidekiqRetryQueueJob < ApplicationJob
  if respond_to?(:sidekiq_options)
    sidekiq_options retry: 2, retry_queue: "low"
    sidekiq_retry_in { 1 }
  end

  def perform(order_id)
    Order.find(order_id).update!(state: "paid")
  end
end
