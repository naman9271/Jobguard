class RepeatedEmailJob < ApplicationJob
  retry_on StandardError, wait: 1.second, attempts: 3

  def perform(order_id)
    OutboxEmail.create!(order_id: order_id, kind: "confirmation", dedupe_key: SecureRandom.uuid)
  end
end
