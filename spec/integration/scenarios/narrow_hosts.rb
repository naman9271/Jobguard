JobGuard.configure do |config|
  config.adapter = :sidekiq
  config.allowed_hosts = ["127.0.0.1"]
end
