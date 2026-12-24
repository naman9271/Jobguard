host = ENV.fetch("POSTGRES_HOST", "127.0.0.1")
port = ENV.fetch("POSTGRES_PORT", "5439")

JobGuard.configure do |config|
  config.adapter = ENV.fetch("JOBGUARD_ADAPTER")
  config.allowed_hosts = %w[127.0.0.1 localhost redis postgres]
  config.worker_env = { "DATABASE_URL" => "postgresql://jobguard:jobguard@#{host}:#{port}/jobguard_demo_test_queue" }
end
