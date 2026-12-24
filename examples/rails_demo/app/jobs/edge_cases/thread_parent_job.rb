module EdgeCases
  class ThreadParentJob < ApplicationJob
    def perform(order_id)
      Thread.new { Rails.application.executor.wrap { PackItemJob.perform_later(order_id, 1) } }.join
    end
  end
end
