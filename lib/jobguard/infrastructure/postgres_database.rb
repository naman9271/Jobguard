module JobGuard
  module Infrastructure
    class PostgresDatabase
      SCHEMA_TABLES = %w[schema_migrations ar_internal_metadata].freeze

      TABLES_SQL = <<~SQL.freeze
        SELECT format('%I.%I', n.nspname, c.relname) AS qualified, c.relname AS name
        FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
        WHERE c.relkind IN ('r', 'p') AND n.nspname NOT LIKE 'pg\\_%' AND n.nspname <> 'information_schema'
      SQL

      attr_reader :config_name, :endpoint

      def self.from_active_record(environment)
        return [] unless defined?(::ActiveRecord::Base)

        connected = ::ActiveRecord::Base.connection_handler.connection_pool_list(:all).map(&:db_config)
        (configured(environment) + connected.map { |config| new(config) }).uniq { |database| database.endpoint.fingerprint }
      end

      def self.configured(environment)
        return [] unless defined?(::ActiveRecord::Base)

        ::ActiveRecord::Base.configurations.configs_for(env_name: environment, include_hidden: true).map { |config| new(config) }
      end

      def initialize(db_config)
        @config_name = db_config.name
        @settings = db_config.configuration_hash.transform_keys(&:to_sym)
        unless %w[postgresql postgis].include?(db_config.adapter.to_s)
          raise PreflightError,
                "database #{config_name.inspect} uses the #{db_config.adapter} adapter; JobGuard can only verify ownership of PostgreSQL databases"
        end

        @endpoint = Endpoint.new(
          role: "database #{config_name.inspect}", store: "postgresql",
          host: normalized_host, port: (@settings[:port] || ENV["PGPORT"] || 5432).to_i, name: @settings[:database].to_s
        )
      end

      def description
        "database #{config_name.inspect}"
      end

      def verify_host!(allowed_hosts)
        endpoint.verify_allowed!(allowed_hosts)
      end

      def read_marker
        with_connection do |connection|
          connection.exec("SELECT shobj_description(oid, 'pg_database') AS marker FROM pg_database WHERE datname = current_database()")
                    .first&.fetch("marker")
        end
      end

      def write_marker(marker)
        with_connection do |connection|
          name = connection.quote_ident(connection.db)
          connection.exec("COMMENT ON DATABASE #{name} IS '#{connection.escape_string(marker)}'")
        end
      end

      def empty?
        with_connection do |connection|
          connection.exec(TABLES_SQL).none? do |row|
            next false if SCHEMA_TABLES.include?(row["name"])

            connection.exec("SELECT EXISTS (SELECT 1 FROM #{row["qualified"]}) AS filled").first["filled"] == "t"
          end
        end
      end

      private

      def normalized_host
        raise UnsafeEndpointError, "database #{config_name.inspect} sets hostaddr, which bypasses host checks" if @settings[:hostaddr] || ENV["PGHOSTADDR"]
        if @settings[:service] || ENV["PGSERVICE"]
          raise UnsafeEndpointError,
                "database #{config_name.inspect} uses a connection service file, which hides its host"
        end

        host = (@settings[:host] || ENV.fetch("PGHOST", nil)).to_s
        host.empty? || host.start_with?("/") ? "localhost" : host
      end

      def with_connection
        require "pg"
        connection = PG.connect(connection_params)
        yield connection
      rescue PG::Error => e
        raise PreflightError, "#{description} is not reachable (#{e.class}); is the service running and the database created?"
      ensure
        connection&.close
      end

      def connection_params
        params = @settings.dup
        params[:user] = params.delete(:username) if params[:username]
        params[:dbname] = params.delete(:database) if params[:database]
        allowed = PG::Connection.conndefaults_hash.keys
        params.slice(*allowed).compact.merge(connect_timeout: 5, application_name: "jobguard-preflight")
      end
    end
  end
end
