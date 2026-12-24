class NativePaymentJob
  include Sidekiq::Job

  sidekiq_options retry: 2, retry_queue: "low"
  sidekiq_retry_in { 1 }

  def perform(order_id)
    order = Order.find(order_id)
    FakePaymentProvider.charge(reference: order.reference, amount_cents: order.amount_cents, idempotency_key: "charge-#{order.reference}")
    order.update!(state: "paid")
  end
end
