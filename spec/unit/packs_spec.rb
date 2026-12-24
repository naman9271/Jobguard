require "support/file_queue_adapter"

RSpec.describe JobGuard::Pack do
  let(:document) do
    {
      "name" => "shop", "version" => 1, "summary" => "s", "backends" => ["sidekiq"], "limits" => { "timeout_seconds" => 20 },
      "parameters" => { "point" => { "type" => "checkpoint" } },
      "scenarios" => [{ "id" => "retry", "scenario" => "retry_after_failure", "fault" => { "type" => "raise_once", "checkpoint" => "${point}" } }]
    }
  end

  def problems(**changes)
    described_class.new(document.merge(changes.transform_keys(&:to_s))).problems
  end

  def write(name, text)
    path = File.join(workspace, "spec/jobguard/packs", name)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, text)
    path
  end

  it "ships only valid packs with distinct names" do
    packs = described_class.all(workspace)
    expect(packs.map(&:name)).to match_array(%w[ecommerce email external_api files migration payments transactions webhooks workflows])
    expect(packs.flat_map(&:problems)).to eq([])
    expect(packs.map(&:destructive?).uniq).to eq([false])
  end

  it "names what is wrong with a pack" do
    scenario = document["scenarios"].first
    {
      /unknown keys: run/ => { run: "rm" }, /version must be 1/ => { version: 2 }, /name must match/ => { name: "../x" },
      /backends must/ => { backends: ["resque"] }, /timeout_seconds is out/ => { limits: { "timeout_seconds" => 0 } },
      /limits only/ => { limits: { "cpu" => 1 } }, /needs jobguard/ => { requires: { "jobguard" => ">= 99" } },
      /not a version/ => { requires: { "jobguard" => "x y" } }, /requires must/ => { requires: { "rails" => "8" } },
      /parameters must/ => { parameters: [1] }, /unknown type/ => { parameters: { "point" => { "type" => "code" } } },
      /must be a mapping/ => { scenarios: [1] }, /1 to 50/ => { scenarios: [] }, /more than once/ => { scenarios: [scenario, scenario] },
      /unknown scenario/ => { scenarios: [scenario.merge("scenario" => "boom")] }, /unknown keys: ruby/ => { scenarios: [scenario.merge("ruby" => "exit")] },
      /needs a fault/ => { scenarios: [scenario.except("fault")] }, /does not take/ => { scenarios: [scenario.merge("fault" => { "type" => "kill_worker" })] },
      /unknown kind/ => { scenarios: [scenario.merge("idempotent" => "x")] }, /undeclared parameter/ => { parameters: {} },
      /unknown fault keys/ => { scenarios: [scenario.merge("fault" => scenario["fault"].merge("code" => "x"))] },
      /env and plan/ => { scenarios: [scenario.merge("dependency" => { "url" => "http://x" })] },
      /plan/ => { scenarios: [scenario.merge("dependency" => { "env" => "A", "plan" => ["explode"] })] },
      /default of point/ => { parameters: { "point" => { "type" => "checkpoint", "default" => "a b" } } }
    }.each { |message, change| expect(problems(**change).join("\n")).to match(message), change.inspect }
    expect(problems).to eq([])
  end

  it "loads plain data only" do
    [
      "--- !ruby/object:Object {}", "a: &x 1\nb: *x", "- 1", "a: [", "x: \xFF"
    ].each_with_index do |text, index|
      path = write("bad#{index}.yml", text)
      expect { described_class.read(path) }.to raise_error(JobGuard::DefinitionError)
    end
    expect { described_class.read(write("big.yml", "a" * 300_000)) }.to raise_error(JobGuard::DefinitionError, /larger/)
  end

  it "finds local packs and refuses unknown, repeated or invalid ones" do
    write("shop.yml", YAML.dump(document))
    expect(described_class.find("shop", workspace)).not_to be_built_in
    expect { described_class.find("nope", workspace) }.to raise_error(JobGuard::DefinitionError, /no pack/)
    write("again.yml", YAML.dump(document))
    expect { described_class.find("shop", workspace) }.to raise_error(JobGuard::DefinitionError, /more than once/)
    write("broken.yml", YAML.dump(document.merge("name" => "broken", "version" => 3)))
    expect { described_class.find("broken", workspace) }.to raise_error(JobGuard::DefinitionError, /not valid/)
  end

  it "accepts a beta of the version a pack asks for" do
    needs = ->(requirement) { described_class.new(document.merge("requires" => { "jobguard" => requirement })).problems }
    stub_const("JobGuard::VERSION", "0.1.0.beta1")

    expect([">= 0.1.0", "~> 0.1", ">= 0.1.0.beta1"].flat_map(&needs)).to be_empty
    expect(needs.call(">= 0.2")).to eq(["it needs jobguard >= 0.2, this is 0.1.0.beta1"])
    expect(described_class.all(workspace).flat_map(&:problems)).to be_empty
  end

  it "binds a pack to a job and checks its settings" do
    pack = described_class.new(document)
    job = Class.new { def self.name = "PayJob" }
    subject = -> { JobGuard::Subject.new.job(job, 1).expect("paid", equals: 1) { 1 } }

    expect { pack.build(pack.scenarios.first, subject.call) }.to raise_error(JobGuard::DefinitionError, /needs .set\(point/)
    expect { pack.build(pack.scenarios.first, subject.call.set(point: "a b")) }.to raise_error(JobGuard::DefinitionError, /not a valid/)
    expect { pack.build(pack.scenarios.first, subject.call.set(point: "a", x: 1)) }.to raise_error(JobGuard::DefinitionError, /no parameter x/)
    expect { pack.build(pack.scenarios.first, JobGuard::Subject.new.set(point: "a")) }.to raise_error(JobGuard::DefinitionError, /has to name a job/)
  end

  it "counts what the local server accepted when the binding does not" do
    JobGuard.configure { |config| config.adapter = :file_queue }
    subject = ->(&block) { JobGuard::Subject.new.job(OnceJob, "x").set(url_variable: "SHOP_URL").tap { |item| block&.call(item) } }
    pack = described_class.find("external_api", workspace)
    outage, timeout, lost = pack.scenarios.map { |item| pack.build(item, subject.call).build }
    path = pack.build(pack.scenarios.first, subject.call { |item| item.path("/charges") }).build
    seen = Struct.new(:paths) { def accepted_effects(path) = path == "/charges" ? 1 : 2 }.new

    expect([outage, timeout].map { |spec| [spec.idempotency, spec.probes.map(&:name)] }).to eq([[nil, ["accepted effects"]]] * 2)
    expect(lost.idempotency.kind).to eq(:api)
    expect([outage, path].map { |spec| spec.probes.first.evaluate(seen, timeout: 5).actual }).to eq([2, 1])
  end

  it "knows which checkpoint comes after the effect" do
    subject = JobGuard::Subject.new.job(OnceJob, "x").set(after_charge: "charged").accepted { 1 }.state("paid", equals: 1) { 1 }
    JobGuard.configure { |config| config.adapter = :file_queue }
    pack = described_class.find("payments", workspace)

    expect(pack.build(pack.scenarios[1], subject).build.idempotency.after_points).to eq(["charged"])
    wrong = document.merge("scenarios" => [document["scenarios"].first.merge("after" => "a b")])
    expect(described_class.new(wrong).problems.join).to include("after must name a checkpoint")
  end
end
