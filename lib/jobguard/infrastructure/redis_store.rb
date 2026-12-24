module JobGuard
  module Infrastructure
    class RedisStore
      attr_reader :endpoint

      def initialize
        config = ::Sidekiq.redis(&:config)
        unless config.respond_to?(:host) && !config.respond_to?(:sentinels) && !config.respond_to?(:nodes)
          raise UnsafeEndpointError, "Sidekiq is configured for Redis Sentinel or Cluster; JobGuard needs a single dedicated Redis instance"
        end

        @endpoint = Endpoint.new(
          role: "Sidekiq Redis", store: "redis", host: config.path ? "localhost" : config.host.to_s,
          port: config.path ? 0 : config.port.to_i, name: config.db.to_s
        )
      end

      def description
        "Sidekiq Redis"
      end

      def verify_host!(allowed_hosts)
        endpoint.verify_allowed!(allowed_hosts)
      end

      def read_marker
        call("GET", Ownership::REDIS_KEY)
      end

      def write_marker(marker)
        call("SET", Ownership::REDIS_KEY, marker)
      end

      def empty?
        call("INFO", "keyspace").to_s.lines.none? { |line| line.start_with?("db") }
      end

      def version
        call("INFO", "server").to_s[/^redis_version:(\S+)/, 1]
      end

      private

      def call(*command)
        ::Sidekiq.redis { |connection| connection.call(*command) }
      rescue ::RedisClient::Error => e
        raise PreflightError, "Sidekiq Redis is not reachable (#{e.class}); is the service running?"
      end
    end
  end
end
