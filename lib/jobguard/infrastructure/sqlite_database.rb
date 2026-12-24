module JobGuard
  module Infrastructure
    class SqliteDatabase
      MARKER_VIEW = "jobguard_owner".freeze
      TABLES_SQL = "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'".freeze

      attr_reader :config_name, :endpoint, :path

      def initialize(db_config)
        @config_name = db_config.name
        @environment = db_config.env_name
        @root = File.realpath(self.class.root)
        @path = locate(db_config.database.to_s)
        @endpoint = Endpoint.new(role: description, store: "sqlite", host: "localhost", port: 0, name: @path)
      end

      def self.root
        defined?(::Rails) && ::Rails.respond_to?(:root) && ::Rails.root ? ::Rails.root.to_s : Dir.pwd
      end

      def description
        "database #{config_name.inspect}"
      end

      def verify_host!(_allowed_hosts)
        raise UnsafeEndpointError, "#{description} is a file outside the application directory" unless path.start_with?("#{@root}/")

        other = ::ActiveRecord::Base.configurations.configurations.find do |config|
          config.env_name != "test" && config.adapter.to_s == "sqlite3" && same_file?(config.database.to_s)
        end
        raise UnsafeEndpointError, "#{description} is the same file as a database of the #{other.env_name} environment" if other

        endpoint
      end

      def read_marker
        with_file(readonly: true) do |database|
          known = database.get_first_value("SELECT 1 FROM sqlite_master WHERE type = 'view' AND name = ?", [MARKER_VIEW])
          database.get_first_value("SELECT marker FROM #{MARKER_VIEW}") if known
        end
      end

      def write_marker(marker)
        with_file { |database| database.execute("CREATE VIEW #{MARKER_VIEW} AS SELECT '#{marker.gsub("'", "''")}' AS marker") }
      end

      def empty?
        with_file(readonly: true) do |database|
          tables = database.execute(TABLES_SQL).map(&:first) - Databases::SCHEMA_TABLES
          tables.none? { |name| database.get_first_value("SELECT 1 FROM \"#{name.gsub('"', '""')}\" LIMIT 1") }
        end
      end

      private

      def locate(name)
        if name.empty? || name.include?(":memory:") || name.start_with?("file:")
          raise PreflightError, "#{description} is not a plain SQLite file; a worker process needs a file it can open by itself"
        end

        resolve(name)
      end

      def resolve(name)
        full = File.expand_path(name, @root)
        File.exist?(full) ? File.realpath(full) : full
      end

      def same_file?(name)
        !name.empty? && !name.include?(":memory:") && resolve(name.delete_prefix("file:").split("?").first.to_s) == path
      end

      def with_file(readonly: false)
        require "sqlite3"
        raise PreflightError, "#{description} does not exist; create it with bin/rails db:prepare" unless File.file?(path)

        database = ::SQLite3::Database.new(path, readonly: readonly)
        database.busy_timeout = 5000
        yield database
      rescue ::SQLite3::Exception => e
        raise PreflightError, "#{description} cannot be read (#{e.class})"
      ensure
        database&.close
      end
    end
  end
end
