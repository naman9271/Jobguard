class GatewayPaymentJob < ApplicationJob
  retry_on PaymentGateway::Unavailable, wait: 1.second, attempts: 5

  def perform(order_id, stable_key: true)
    order = Order.find(order_id)
    key = stable_key ? "charge-#{order.reference}" : SecureRandom.uuid
    PaymentGateway.charge(reference: order.reference, idempotency_key: key)
    order.update!(state: "paid")
  end
end
