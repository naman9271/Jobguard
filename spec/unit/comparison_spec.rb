require "jobguard/comparison"

RSpec.describe JobGuard::Comparison do
  def compare(code, timeout: 20)
    script = File.join(workspace, "fake.rb")
    File.write(script, <<~RUBY)
      require "json"
      adapter = ARGV[ARGV.index("--adapter") + 1]
      output = ARGV[ARGV.index("--output") + 1]
      report = ->(status, **extra) { File.write(output, JSON.generate(results: [{ name: "pay", status: status, assertions: [], evidence: {} }.merge(extra)])) }
      #{code}
    RUBY
    described_class.new(adapters: %w[one two], arguments: [], command: [RbConfig.ruby, script], chdir: workspace, timeout: timeout).call
  end

  it "shows where backends differ and what they do not support" do
    comparison = compare('report.(adapter == "one" ? "passed" : "unsupported"); exit(adapter == "one" ? 0 : 2)')

    expect(comparison.exit_code).to eq(2)
    expect(comparison.to_h["scenarios"].first).to include("statuses" => { "one" => "passed", "two" => "unsupported" }, "unsupported" => ["two"])
    expect(comparison.render("text")).to include("differs in status: one=passed, two=unsupported", "do not mean the backends give the same guarantees")
  end

  it "says when nothing differed" do
    comparison = compare('report.("passed")')

    expect(comparison.exit_code).to eq(0)
    expect(comparison.render("text")).to include("no observed differences")
  end

  it "never reads an unusual exit code as success" do
    expect(compare('report.("passed"); exit(adapter == "one" ? 0 : 99)').exit_code).to eq(2)
    expect(compare('report.("passed"); Process.kill(:KILL, Process.pid) if adapter == "two"').exit_code).to eq(2)
  end

  it "reports runs without a report" do
    expect(compare("exit(0)").to_h).to include("exit_code" => 2, "adapters" => all(include("error" => /no report/)))
  end

  it "stops a run that exceeds its time limit, even a stubborn one" do
    stub_const("#{described_class}::TEARDOWN_SECONDS", 0.5)
    comparison = compare("trap(:INT) {}; File.write(\"pid-\#{adapter}\", Process.pid); sleep", timeout: 1.5)

    expect(comparison.exit_code).to eq(2)
    pids = Dir[File.join(workspace, "pid-*")].map { |path| File.read(path).to_i }
    expect(pids.size).to eq(2)
    expect(pids.select { |pid| JobGuard::Infrastructure::ProcessTable.running?(pid) }).to be_empty
  end

  it "needs two adapters" do
    expect { described_class.new(adapters: %w[one one], arguments: [], command: [], chdir: ".", timeout: 1) }.to raise_error(JobGuard::ConfigurationError)
  end
end
