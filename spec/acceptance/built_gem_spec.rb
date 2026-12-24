require "bundler"
require "digest"
require "fileutils"
require "json"
require "open3"
require "rubygems/package"
require "tmpdir"

RSpec.describe "the built gem in a clean application" do
  before(:context) do
    @sandbox = Dir.mktmpdir("jobguard-acceptance")
    @app = File.join(@sandbox, "app")
    @gem = File.join(@sandbox, "jobguard.gem")
    @environment = {
      "BUNDLE_PATH" => File.join(@sandbox, "bundle"), "BUNDLE_APP_CONFIG" => File.join(@sandbox, "config"),
      "BUNDLE_GEMFILE" => nil, "RAILS_ENV" => "test", "JOBGUARD_ENABLED" => "1"
    }
    root = File.expand_path("../..", __dir__)
    run!("gem", "build", "jobguard.gemspec", "--strict", "--output", @gem, chdir: root)
    prepare_app(root)
    install_gem
  end

  after(:context) { FileUtils.remove_entry(@sandbox) }

  def run(*command, chdir: @app, env: {})
    out, err, status = Bundler.with_unbundled_env { Open3.capture3(@environment.merge(env), *command, chdir: chdir) }
    [out, err, status.exitstatus]
  end

  def run!(*command, **options)
    out, err, code = run(*command, **options)
    raise "#{command.join(" ")} exited with #{code}\n#{out}\n#{err}" unless code.zero?

    out
  end

  def prepare_app(root)
    FileUtils.mkdir_p(@app)
    source = File.join(root, "examples/rails_demo")
    entries = Dir.children(source) - %w[tmp log Gemfile.lock .bundle]
    FileUtils.cp_r(entries.map { |entry| File.join(source, entry) }, @app)
    FileUtils.rm_f(File.join(@app, "db/queue_schema.rb"))
    gemfile = File.join(@app, "Gemfile")
    File.write(gemfile, File.read(gemfile).sub(/gem "jobguard".*/, %(gem "jobguard", "#{JobGuard::VERSION}")))
  end

  def install_gem
    target = File.join(@sandbox, "bundle", "ruby", RbConfig::CONFIG["ruby_version"])
    run!("gem", "install", "--local", "--no-document", "--install-dir", target, @gem)
    run!("bundle", "install", "--prefer-local", "--jobs", "4")
    run!("bin/setup")
  end

  it "packages only the library, its schemas and its documentation" do
    files = Gem::Package.new(@gem).contents

    expect(files.map { |file| file.split("/").first }.uniq).to match_array(%w[CHANGELOG.md LICENSE.txt README.md SECURITY.md docs exe lib schemas])
    expect(files).to include("lib/jobguard/reporters/html.erb", "schemas/result-v1.json", "exe/jobguard")
  end

  it "is loaded from the installed package" do
    location = run!("bundle", "exec", "ruby", "-e", "puts Gem.loaded_specs.fetch('jobguard').full_gem_path")

    expect(location).to start_with(@sandbox)
  end

  it "answers doctor and capabilities" do
    expect(run!("bundle", "exec", "jobguard", "doctor", "--adapter", "sidekiq")).not_to include("FAIL")
    expect(run!("bundle", "exec", "jobguard", "capabilities", "--adapter", "solid_queue")).to include("yes duplicate_replay")
  end

  %w[sidekiq solid_queue good_job].each do |adapter|
    it "separates safe from unsafe jobs on #{adapter}" do
      verdicts = %w[safe unsafe].to_h do |kind|
        out, err, code = run("bundle", "exec", "jobguard", "run", "--adapter", adapter, "--file", "spec/jobguard/#{kind}_scenarios.rb",
                             "--only", "charge", "--format", "json")
        raise err if out.empty?

        [kind, [code, JSON.parse(out)["results"].map { |result| result["status"] }]]
      end

      expect(verdicts).to eq(
        "safe" => [0, %w[passed passed passed]],
        "unsafe" => [1, %w[failed failed failed]]
      )
    end
  end

  it "passes the RSpec and Minitest examples" do
    expect(run!("bundle", "exec", "rspec", "spec/reliability")).to include("0 failures")
    expect(run!("bundle", "exec", "ruby", "-Itest", "test/reliability/payment_test.rb")).to include("0 failures, 0 errors")
  end
end
