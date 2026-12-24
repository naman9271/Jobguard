class ShipOrderJob < ApplicationJob
  class Undeliverable < StandardError; end

  UNDELIVERABLE_CENTS = 666

  discard_on(Undeliverable) { |job, _error| RefundOrderJob.perform_later(job.arguments.first) }

  def perform(order_id)
    order = Order.find(order_id)
    raise Undeliverable, "no carrier takes this parcel" if order.amount_cents == UNDELIVERABLE_CENTS

    order.update!(state: "shipped")
  end
end
