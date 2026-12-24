module JobGuard
  module Infrastructure
    module Databases
      SCHEMA_TABLES = %w[schema_migrations ar_internal_metadata].freeze
      STORES = {
        "postgresql" => ->(config) { PostgresDatabase.new(config) }, "postgis" => ->(config) { PostgresDatabase.new(config) },
        "sqlite3" => ->(config) { SqliteDatabase.new(config) }
      }.freeze

      module_function

      def in_use(environment)
        return [] unless defined?(::ActiveRecord::Base)

        connected = ::ActiveRecord::Base.connection_handler.connection_pool_list(:all).map(&:db_config)
        (configured(environment) + connected.map { |config| build(config) }).uniq { |database| database.endpoint.fingerprint }
      end

      def configured(environment)
        return [] unless defined?(::ActiveRecord::Base)

        ::ActiveRecord::Base.configurations.configs_for(env_name: environment, include_hidden: true).map { |config| build(config) }
      end

      def build(config)
        store = STORES[config.adapter.to_s]
        return store.call(config) if store

        raise PreflightError,
              "database #{config.name.inspect} uses the #{config.adapter} adapter; JobGuard can only verify ownership of PostgreSQL and SQLite databases"
      end
    end
  end
end
