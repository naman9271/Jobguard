ENV["RAILS_ENV"] ||= "test"
ENV["JOBGUARD_ENABLED"] ||= "1"

require_relative "../config/environment"
require "rails/test_help"
require "jobguard/minitest"
require_relative "../spec/jobguard/config"
require_relative "../spec/jobguard/fixtures"
