module EdgeCases
  class NativeChildJob
    include Sidekiq::Job

    def perform(*); end
  end
end
