module JobGuard
  module Infrastructure
    class Preflight
      Check = Data.define(:name, :ok, :message) do
        def ok?
          ok
        end

        def to_h
          { "name" => name, "ok" => ok, "message" => Redactor.scrub(message.to_s) }
        end
      end

      MARKER = "JOBGUARD_ENABLED".freeze

      def self.verify_environment!(env = ENV)
        declared = { "RAILS_ENV" => env["RAILS_ENV"], "RACK_ENV" => env["RACK_ENV"] }.compact.reject { |_, value| value.empty? }
        declared["Rails.env"] = ::Rails.env.to_s if defined?(::Rails) && ::Rails.respond_to?(:env)
        raise UnsafeEnvironmentError, "no environment is declared; set RAILS_ENV=test" if declared.empty?

        wrong = declared.reject { |_, value| value == "test" }
        raise UnsafeEnvironmentError, "refusing to run: #{wrong.keys.join(", ")} is not \"test\"" if wrong.any?
      end

      def self.verify_opt_in!(env = ENV)
        return if env[MARKER] == "1"

        raise UnsafeEnvironmentError, "#{MARKER}=1 is not set; it confirms that this environment is disposable"
      end

      attr_reader :config, :adapter

      def initialize(config:, adapter:)
        @config = config
        @adapter = adapter
      end

      def verify!(target: nil)
        steps(target).map(&:last).each(&:call)
        nil
      end

      def report
        blocked = false
        steps(nil).map do |name, step|
          next Check.new(name: name, ok: false, message: "skipped because an earlier check failed") if blocked

          message = step.call
          Check.new(name: name, ok: true, message: message.is_a?(String) ? message : "ok")
        rescue Error => e
          blocked = true
          Check.new(name: name, ok: false, message: e.message)
        end
      end

      def owner
        config.owner || application_name
      end

      def resources
        @resources ||= (adapter.stores + PostgresDatabase.from_active_record("test")).uniq { |item| item.endpoint.fingerprint }
      end

      def endpoints
        (adapter.stores + PostgresDatabase.configured("test")).to_h { |item| [item.endpoint.role, item.endpoint.fingerprint] }
      end

      def verify_hosts!
        resources.each { |resource| resource.verify_host!(config.allowed_hosts) }
        "#{resources.size} endpoint(s) on allowed hosts"
      end

      def verify_ownership!
        raise OwnershipError, "no queue or database endpoint was found to verify" if resources.empty? && adapter.requires_store?

        resources.each { |resource| Ownership.verify!(resource, owner) }
        "claimed by #{owner}"
      end

      private

      def steps(target)
        [
          ["environment", -> { self.class.verify_environment! && "ok" }],
          ["opt-in marker", -> { self.class.verify_opt_in! }],
          ["platform", -> { verify_platform! }],
          ["queue backend", -> { adapter.verify_installed! }],
          ["endpoints", -> { verify_hosts! }],
          ["ownership", -> { verify_ownership! }],
          ["backend mode", -> { adapter.verify_backend_mode!(target) }],
          ["transactions", -> { verify_no_open_transaction! }]
        ]
      end

      def verify_platform!
        unless Process.respond_to?(:getpgid) && !Gem.win_platform?
          raise PreflightError,
                "real worker runs need process groups, which this platform does not provide"
        end

        "#{RUBY_ENGINE} #{RUBY_VERSION} on #{RUBY_PLATFORM}"
      end

      def verify_no_open_transaction!
        return "Active Record not loaded" unless defined?(::ActiveRecord::Base)

        open = ::ActiveRecord::Base.connection_handler.connection_pool_list(:all).any? do |pool|
          pool.active_connection? && pool.with_connection(&:open_transactions).positive?
        end
        return "no surrounding transaction" unless open

        raise PreflightError,
              "a database transaction is already open around this scenario, so a worker process could not see its fixtures. " \
              "Turn off transactional tests for this group (RSpec: tag it with :jobguard)"
      end

      def application_name
        if defined?(::Rails) && ::Rails.respond_to?(:application) && ::Rails.application
          name = ::Rails.application.class.name.to_s.split("::").first
          return underscore(name) unless name.to_s.empty?
        end
        File.basename(config.app_path).gsub(/[^a-zA-Z0-9_.-]/, "_")
      end

      def underscore(name)
        name.gsub(/([a-z\d])([A-Z])/, '\1_\2').downcase
      end
    end
  end
end
