require_relative "boot"

require "rails"
require "active_model/railtie"
require "active_job/railtie"
require "active_record/railtie"
require "sidekiq"
require "solid_queue"
require "good_job"

Bundler.require(*Rails.groups)

module RailsDemo
  class Application < Rails::Application
    config.load_defaults 8.0
    config.root = File.expand_path("..", __dir__)
    config.eager_load = false
    config.secret_key_base = "demo-only-not-a-secret"
    config.active_record.dump_schema_after_migration = false
    config.active_job.queue_adapter = ENV.fetch("JOBGUARD_ADAPTER", "sidekiq").then { |name| name == "direct" ? "sidekiq" : name }.to_sym
    config.solid_queue.connects_to = { database: { writing: :queue } } unless ENV["DEMO_SHARED_QUEUE"]
    config.good_job.execution_mode = :external
    config.good_job.dequeue_query_sort = :scheduled_at
  end
end
