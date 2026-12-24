module EdgeCases
  class NothingJob < ApplicationJob
    def perform(*); end
  end
end
