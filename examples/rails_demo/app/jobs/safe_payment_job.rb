class SafePaymentJob < ApplicationJob
  retry_on StandardError, wait: 1.second, attempts: 3

  def perform(order_id)
    order = Order.find(order_id)
    FakePaymentProvider.charge(reference: order.reference, amount_cents: order.amount_cents, idempotency_key: "charge-#{order.reference}")
    TestHooks.checkpoint(:after_charge)
    order.update!(state: "paid")
  end
end
