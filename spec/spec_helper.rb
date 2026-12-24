if ENV["COVERAGE"] == "1"
  require "simplecov"
  SimpleCov.start do
    enable_coverage :branch
    skip "/spec/"
    skip "/examples/"
    %w[adapters/sidekiq adapters/solid_queue adapters/good_job worker/boot worker/entry infrastructure/postgres_database
       infrastructure/redis_store scenarios/transaction comparison integrations/adapter_contract].each { |path| skip "/lib/jobguard/#{path}" }
    minimum_coverage line: 90
  end
end

ENV["RAILS_ENV"] = "test"
ENV["JOBGUARD_ENABLED"] = "1"

require "tmpdir"
require "jobguard"
require "support/result_factory"

module Helpers
  def build_config(**)
    JobGuard::Configuration.new(app_root: workspace, seed: 1, **).finalize!
  end

  def workspace
    @workspace ||= Dir.mktmpdir("jobguard-spec")
  end

  def with_env(values)
    previous = values.keys.to_h { |key| [key, ENV.fetch(key, nil)] }
    values.each { |key, value| ENV[key] = value }
    yield
  ensure
    previous.each { |key, value| ENV[key] = value }
  end
end

RSpec.configure do |config|
  config.include Helpers
  config.include ResultFactory
  config.disable_monkey_patching!
  config.expect_with(:rspec) { |expectations| expectations.syntax = :expect }
  config.mock_with(:rspec) { |mocks| mocks.verify_partial_doubles = true }
  config.define_derived_metadata(file_path: %r{/spec/integration/}) { |metadata| metadata[:integration] = true }

  config.before { JobGuard.reset! }
  config.after do
    JobGuard.reset!
    FileUtils.remove_entry(@workspace) if @workspace && File.directory?(@workspace)
  end
end
