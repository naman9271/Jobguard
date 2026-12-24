class LimitedRetryJob < ApplicationJob
  sidekiq_options retry: false if respond_to?(:sidekiq_options)
  retry_on StandardError, wait: 1.second, attempts: 3

  def perform(order_id)
    TestHooks.checkpoint(:before_update)
    Order.find(order_id).update!(state: "paid")
  end
end
