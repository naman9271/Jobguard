redis = { url: ENV.fetch("REDIS_URL", "redis://127.0.0.1:6399/0") }

Sidekiq.configure_client { |config| config.redis = redis }
Sidekiq.configure_server do |config|
  config.redis = redis
  config.capsule("reports") { |capsule| capsule.queues = %w[reports] } if ENV["DEMO_CAPSULE"]
end
