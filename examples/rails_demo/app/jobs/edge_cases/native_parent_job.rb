module EdgeCases
  class NativeParentJob
    include Sidekiq::Job

    def perform
      NativeChildJob.perform_async
      NativeChildJob.perform_in(1)
      NativeChildJob.set(queue: "critical").perform_async
      NothingJob.set(wait: 1.second).perform_later
    end
  end
end
