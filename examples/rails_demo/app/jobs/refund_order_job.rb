class RefundOrderJob < ApplicationJob
  def perform(order_id)
    Order.find(order_id).update!(state: "refunded")
  end
end
