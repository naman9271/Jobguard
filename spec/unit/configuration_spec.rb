RSpec.describe JobGuard::Configuration do
  def problems(**options)
    build_config(**options)
    nil
  rescue JobGuard::ConfigurationError => e
    e.message
  end

  it "has safe defaults" do
    config = build_config

    expect(config).to have_attributes(environment: "test", execution_mode: :real_worker, allow_destructive_faults: false, require_owned_resources: true)
    expect(config.allowed_hosts).to eq(["127.0.0.1", "localhost", "::1"])
  end

  it "is frozen after validation" do
    config = build_config

    expect(config).to be_frozen
    expect(config.allowed_hosts).to be_frozen
    expect { config.timeout_seconds = 5 }.to raise_error(FrozenError)
  end

  it "builds through JobGuard.configure" do
    JobGuard.configure { |config| config.adapter = "sidekiq" }

    expect(JobGuard.configuration.adapter).to eq(:sidekiq)
  end

  it "derives a changed copy without touching the original" do
    config = build_config

    expect(config.with(diagnostics: true).diagnostics).to be(true)
    expect(config.diagnostics).to be(false)
  end

  %w[production staging development ci].each do |name|
    it "refuses the #{name} environment" do
      expect(problems(environment: name)).to include('environment must be "test"')
    end
  end

  it "does not offer a way around ownership checks" do
    expect(problems(require_owned_resources: false)).to include("cannot be turned off")
  end

  [0, -1, Float::INFINITY, Float::NAN, "30", nil, 3601].each do |value|
    it "refuses #{value.inspect} as a timeout" do
      expect(problems(timeout_seconds: value)).to include("timeout_seconds must be a number")
    end
  end

  it "refuses wildcard and empty hosts" do
    expect(problems(allowed_hosts: ["*.example.com"])).to include("wildcards")
    expect(problems(allowed_hosts: [])).to include("at least one host")
  end

  it "refuses artifact directories that are not dedicated" do
    expect(problems(artifacts_dir: "/")).to include("dedicated directory")
    expect(problems(artifacts_dir: ".")).to include("dedicated directory")
    expect(problems(artifacts_dir: " ")).to include("must not be empty")
    expect(problems(artifacts_dir: "a\0b")).to include("null bytes")
  end

  it "refuses an artifact path that is a file" do
    File.write(File.join(workspace, "taken"), "")

    expect(problems(artifacts_dir: "taken")).to include("existing file")
  end

  it "refuses worker variables that would break isolation" do
    expect(problems(worker_env: { "RAILS_ENV" => "production" })).to include("must not override RAILS_ENV")
    expect(problems(worker_env: { "JOBGUARD_RUN_ID" => "x" })).to include("must not override")
    expect(problems(worker_env: { "BAD NAME" => "x" })).to include("invalid variable name")
  end

  it "refuses non-boolean switches, unknown modes and odd owners" do
    message = problems(allow_destructive_faults: "yes", execution_mode: :magic, owner: "a b", seed: "x")

    expect(message).to include("allow_destructive_faults must be true or false", "execution_mode must be one of", "owner must match", "seed must be")
  end

  it "prints variable names but never their values" do
    config = build_config(worker_env: { "PAYMENT_TOKEN" => "super-secret-value" })

    expect(config.to_h["worker_env"]).to eq(["PAYMENT_TOKEN"])
    expect(config.inspect).not_to include("super-secret-value")
  end
end
