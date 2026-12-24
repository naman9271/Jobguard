module EdgeCases
  class BatchParentJob < ApplicationJob
    def perform(order_id)
      GoodJob::Batch.enqueue(on_success: "EdgeCases::BatchDoneJob", order_id: order_id) { NothingJob.perform_later }
    end
  end
end
