module EdgeCases
  class LookupPaymentJob < ApplicationJob
    retry_on StandardError, wait: 1.second, attempts: 4

    def perform(order_id)
      order = Order.find(order_id)
      TestHooks.checkpoint(:after_lookup)
      FakePaymentProvider.charge(reference: order.reference, amount_cents: order.amount_cents, idempotency_key: SecureRandom.uuid)
      TestHooks.checkpoint(:after_charge)
      order.update!(state: "paid")
    end
  end
end
