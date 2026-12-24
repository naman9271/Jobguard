ENV["RAILS_ENV"] ||= "test"
ENV["JOBGUARD_ENABLED"] ||= "1"

require_relative "../config/environment"
require "rspec/rails"
require "jobguard/rspec"
require_relative "jobguard/config"
require_relative "jobguard/fixtures"

RSpec.configure do |config|
  config.use_transactional_fixtures = true
  config.disable_monkey_patching!
end
