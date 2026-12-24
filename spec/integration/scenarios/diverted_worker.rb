database = { host: ENV.fetch("POSTGRES_HOST", "127.0.0.1"), port: ENV.fetch("POSTGRES_PORT", "5439") }

JobGuard.configure do |config|
  config.adapter = ENV.fetch("JOBGUARD_ADAPTER")
  config.allowed_hosts = %w[127.0.0.1 localhost redis postgres]
  config.worker_env = {
    "REDIS_URL" => ENV.fetch("REDIS_URL", "redis://127.0.0.1:6399/0").sub(%r{/\d+\z}, "/9"),
    "DATABASE_URL" => "postgresql://jobguard:jobguard@#{database[:host]}:#{database[:port]}/postgres"
  }
end
