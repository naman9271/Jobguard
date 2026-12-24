require "bundler/setup" if ENV["BUNDLE_GEMFILE"]
$LOAD_PATH.unshift(File.expand_path("../..", __dir__))
require "json"
require "jobguard/worker/boot"

JobGuard::Worker.boot!
