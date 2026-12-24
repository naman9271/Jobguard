visible = ActiveRecord::Base.configurations.configurations
hidden = ActiveRecord::DatabaseConfigurations::HashConfig.new(
  "test", "shadow", { adapter: "postgresql", host: "db.prod.invalid", database: "app_test", database_tasks: false }
)
ActiveRecord::Base.configurations = visible + [hidden]

JobGuard.configure { |config| config.allowed_hosts = %w[127.0.0.1 localhost redis postgres] }
