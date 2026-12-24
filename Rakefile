require "bundler/gem_tasks"
require "rspec/core/rake_task"
require "rubocop/rake_task"

RuboCop::RakeTask.new(:lint)

namespace :spec do
  RSpec::Core::RakeTask.new(:unit) { |task| task.pattern = "spec/unit/**/*_spec.rb" }

  desc "Run the real-worker suites (needs the claimed demo services)"
  RSpec::Core::RakeTask.new(:integration) { |task| task.pattern = "spec/integration/**/*_spec.rb" }

  desc "Install the built gem in a clean copy of the demo and follow the quickstart"
  RSpec::Core::RakeTask.new(:acceptance) { |task| task.pattern = "spec/acceptance/**/*_spec.rb" }
end

desc "Run the unit tests and require 90% line coverage"
task :coverage do
  ENV["COVERAGE"] = "1"
  Rake::Task["spec:unit"].invoke
end

desc "Merge the coverage of every process that ran with script/coverage_probe.rb"
task "coverage:combined" do
  ruby "script/coverage_report.rb"
end

desc "Prepare the demo databases and claim its services"
task :demo do
  Bundler.with_original_env { sh "examples/rails_demo/bin/setup" }
end

desc "Repeat the core scenarios and print timings (RUNS=30 ADAPTERS=sidekiq,solid_queue,good_job)"
task :benchmark do
  ruby "script/benchmark.rb"
end

task default: %i[lint spec:unit]
