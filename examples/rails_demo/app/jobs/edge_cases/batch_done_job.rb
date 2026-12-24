module EdgeCases
  class BatchDoneJob < ApplicationJob
    def perform(batch, _params)
      Order.find(batch.properties[:order_id]).update!(state: "shipped")
    end
  end
end
