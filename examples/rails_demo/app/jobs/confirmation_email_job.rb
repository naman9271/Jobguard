class ConfirmationEmailJob < ApplicationJob
  retry_on StandardError, wait: 1.second, attempts: 3

  def perform(order_id)
    OutboxEmail.insert_all(
      [{ order_id: order_id, kind: "confirmation", dedupe_key: "confirmation-#{order_id}" }],
      unique_by: :dedupe_key
    )
  end
end
