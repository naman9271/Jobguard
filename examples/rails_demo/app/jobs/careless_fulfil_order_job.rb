class CarelessFulfilOrderJob < ApplicationJob
  retry_on StandardError, wait: 1.second, attempts: 3

  def perform(order_id)
    (1..FulfilOrderJob::ITEMS).each { |item| PackItemJob.perform_later(order_id, item) }
  end
end
