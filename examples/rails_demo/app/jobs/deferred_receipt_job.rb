class DeferredReceiptJob < ApplicationJob
  self.enqueue_after_transaction_commit = true

  def perform(order_id)
    order = Order.find(order_id)
    order.receipts.create! if order.paid?
  end
end
