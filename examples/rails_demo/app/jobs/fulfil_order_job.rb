class FulfilOrderJob < ApplicationJob
  retry_on StandardError, wait: 1.second, attempts: 3

  ITEMS = 3

  def perform(order_id)
    order = Order.find(order_id)
    OrderStep.plan(order, (1..ITEMS).map { |item| "pack #{item}" })
    TestHooks.checkpoint(:after_plan)
    OrderStep.dispatch(order) { |name| PackItemJob.perform_later(order.id, name.delete_prefix("pack ").to_i) if name.start_with?("pack ") }
  end
end
