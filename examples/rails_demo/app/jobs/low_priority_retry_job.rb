class LowPriorityRetryJob < ApplicationJob
  retry_on StandardError, wait: 1.second, attempts: 3, queue: "low"

  def perform(order_id)
    Order.find(order_id).update!(state: "paid")
  end
end
