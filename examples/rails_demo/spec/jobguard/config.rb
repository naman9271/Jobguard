JobGuard.configure do |config|
  config.adapter = ENV.fetch("JOBGUARD_ADAPTER", "sidekiq")
  config.timeout_seconds = 30
  config.allowed_hosts = %w[127.0.0.1 localhost redis postgres]
  config.allow_destructive_faults = true
end
