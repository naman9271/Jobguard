class NoRetryJob < ApplicationJob
  sidekiq_options retry: false if respond_to?(:sidekiq_options)

  def perform(order_id)
    Order.find(order_id).update!(state: "paid")
  end
end
