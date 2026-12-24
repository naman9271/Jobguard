class PackItemJob < ApplicationJob
  retry_on StandardError, wait: 1.second, attempts: 3

  def perform(order_id, item)
    order = Order.find(order_id)
    Parcel.insert_all([{ order_id: order_id, item: item }], unique_by: %i[order_id item])
    TestHooks.checkpoint(:after_packing)
    return if Parcel.where(order_id: order_id).count < FulfilOrderJob::ITEMS

    OrderStep.plan(order, ["ship"])
    OrderStep.dispatch(order) { |name| ShipOrderJob.perform_later(order_id) if name == "ship" }
  end
end
