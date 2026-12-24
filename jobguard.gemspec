require_relative "lib/jobguard/version"

Gem::Specification.new do |spec|
  spec.name = "jobguard"
  spec.version = JobGuard::VERSION
  spec.authors = ["Naman Jain"]
  spec.summary = "Reliability tests for Ruby background jobs with real workers and controlled failures"
  spec.description = "Runs Active Job and Sidekiq jobs through the real queue and a separate worker process, injects controlled " \
                     "failures, and checks application-level invariants. Supports Sidekiq OSS, Solid Queue and GoodJob."
  spec.homepage = "https://github.com/naman9271/Jobguard"
  spec.license = "MIT"
  spec.required_ruby_version = ">= 3.3"

  spec.metadata = {
    "source_code_uri" => spec.homepage,
    "documentation_uri" => "#{spec.homepage}/blob/main/docs/quickstart.md",
    "changelog_uri" => "#{spec.homepage}/blob/main/CHANGELOG.md",
    "bug_tracker_uri" => "#{spec.homepage}/issues",
    "rubygems_mfa_required" => "true"
  }

  spec.files = Dir.chdir(__dir__) do
    Dir["lib/**/*.{rb,erb,yml}", "exe/*", "schemas/*.json", "docs/**/*.md", "README.md", "CHANGELOG.md", "LICENSE.txt", "SECURITY.md"]
  end
  spec.bindir = "exe"
  spec.executables = ["jobguard"]
  spec.require_paths = ["lib"]
end
