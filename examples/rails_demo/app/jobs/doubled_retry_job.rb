class DoubledRetryJob < ApplicationJob
  retry_on StandardError, wait: 1.second, attempts: 2

  if respond_to?(:sidekiq_options)
    sidekiq_options retry: 2
    sidekiq_retry_in { 1 }
  end

  def perform(order_id)
    Order.find(order_id).update!(state: "paid")
  end
end
