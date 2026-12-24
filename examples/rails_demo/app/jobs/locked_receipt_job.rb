class LockedReceiptJob < ApplicationJob
  def perform(order_id)
    TestHooks.checkpoint(:before_lock)
    Order.find(order_id).with_lock do
      Receipt.create!(order_id: order_id) unless Receipt.exists?(order_id: order_id)
    end
  end
end
