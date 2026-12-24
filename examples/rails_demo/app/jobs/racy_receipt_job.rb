class RacyReceiptJob < ApplicationJob
  def perform(order_id)
    return if Receipt.exists?(order_id: order_id)

    TestHooks.checkpoint(:after_lookup)
    Receipt.create!(order_id: order_id)
  end
end
