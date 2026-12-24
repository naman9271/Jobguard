require "openssl"

RSpec.describe "evidence files" do
  def path(name)
    File.join(workspace, name)
  end

  def rewrite(file)
    document = JSON.parse(File.read(file))
    yield document
    File.write(file, JSON.generate(document))
    file
  end

  describe JobGuard::ReportFile do
    it "restores results so that they render the same again" do
      results = JobGuard::Status::ALL.map { |status| build_result(status) }
      loaded = described_class.read(save_report(results, path("r.json"))).results

      expect(loaded.map { |result| JSON.generate(result.to_h) }).to eq(results.map { |result| JSON.generate(result.to_h) })
      expect(loaded.map(&:status)).to eq(JobGuard::Status::ALL)
    end

    it "refuses damaged, foreign and newer files" do
      file = save_report(build_result, path("r.json"))
      cases = [
        ->(data) { data["schema_version"] = 2 }, ->(data) { data["results"] = "x" }, ->(data) { data["results"] = [1] },
        ->(data) { data["results"][0]["status"] = "great" }, ->(data) { data["results"][0].delete("evidence") },
        ->(data) { data["results"][0]["timeline"] = [{ "event" => "x" }] }, ->(data) { data["results"][0]["evidence"] = {} },
        ->(data) { data["results"][0]["workflow"] = [] }, ->(data) { data["results"][0]["lineage"] = {} }
      ]
      cases.each do |change|
        copy = path("copy.json")
        FileUtils.cp(file, copy)
        expect { described_class.read(rewrite(copy, &change)) }.to raise_error(JobGuard::ReportError)
      end
      File.write(path("text.json"), "{")
      File.write(path("deep.json"), ("[" * 60) + ("]" * 60))
      File.write(path("list.json"), "[]")
      %w[text.json deep.json list.json none.json].each { |name| expect { described_class.read(path(name)) }.to raise_error(JobGuard::ReportError) }
    end
  end

  describe "JobGuard::ReportFile and hand-edited evidence" do
    def edited(status, &)
      JobGuard::ReportFile.read(rewrite(save_report(build_result(status), path("edited.json")), &))
    end

    it "refuses a report that contradicts itself" do
      message = /contradicts itself/
      expect { edited(:failed) { |data| data["results"][0]["status"] = "passed" } }.to raise_error(JobGuard::ReportError, message)
      expect do
        edited(:failed) do |data|
          data["results"][0]["status"] = "passed"
          data["results"][0]["assertions"][0]["passed"] = true
        end
      end.to raise_error(JobGuard::ReportError, /observed 2/)
      { "at_least" => [1, 2], "at_most" => [3, 2] }.each do |comparator, (actual, expected)|
        change = { "comparator" => comparator, "actual" => actual, "expected" => expected }
        expect { edited(:passed) { |data| data["results"][0]["assertions"][0].merge!(change) } }.to raise_error(JobGuard::ReportError, message)
      end
      expect(edited(:passed) { |data| data["results"][0]["assertions"][0].merge!("actual" => "1.0", "expected" => 1) }.results.size).to eq(1)
    end

    it "refuses repeated keys, numbers without a value and run ids that are paths" do
      file = save_report(build_result, path("r.json"))
      text = File.read(file)
      File.write(file, text.sub('"results":', '"results": [], "results":'))
      expect { JobGuard::ReportFile.read(file) }.to raise_error(JobGuard::ReportError)
      File.write(file, text.sub('"duration_ms": 1000', '"duration_ms": 1e999'))
      expect { JobGuard::ReportFile.read(file) }.to raise_error(JobGuard::ReportError, /too large/)
      expect { edited(:failed) { |data| data["results"][0]["run_id"] = "../../../outside" } }.to raise_error(JobGuard::ReportError, /run_id/)
    end

    it "takes control characters and line breaks out of what it prints" do
      hostile = "x\e]0;owned\a\r\u009b31m\u202e\nPASS: every required observation and invariant held"
      result = edited(:failed) do |data|
        data["results"][0].merge!("name" => hostile, "mode" => hostile, "scenario" => hostile, "adapter" => { "name" => hostile, "version" => nil })
        data["results"][0]["job"]["class"] = hostile
      end.results.first
      text = JobGuard::Reporters::Text.render_one(result)

      expect(text).not_to match(/[\u0000-\u0008\u000b-\u001f\u0080-\u009f\u202e]/)
      expect(text.lines.grep(/^PASS/)).to be_empty
    end

    it "keeps a backend that produced no report visible" do
      document = { "schema_version" => 1, "adapters" => [{ "name" => "sidekiq", "error" => nil, "results" => [build_result.to_h] },
                                                         { "name" => "good_job", "error" => "the run produced no report", "results" => [] }] }
      results = JobGuard::ReportFile.new(JSON.parse(JSON.generate(document))).results

      expect(results.map(&:status)).to contain_exactly(:passed, :infrastructure_error)
      expect(JobGuard::Badge.new(results).message).to start_with("1 of 2 scenarios passed, 1 infrastructure error")
    end
  end

  describe JobGuard::Passport do
    let(:key) { OpenSSL::PKey.generate_key("ED25519") }

    def states(passport, **)
      passport.verify(now: Time.utc(2026, 12, 26), **).to_h { |check| [check.name, check.state] }
    end

    def reopen(passport, &change)
      File.write(path("p.json"), passport.envelope.to_json)
      rewrite(path("p.json"), &change) if change
      described_class.read(path("p.json"))
    end

    it "verifies what it wrote" do
      passport = reopen(described_class.create([build_result]).sign(key))

      expect(states(passport, key: key)).to eq(
        "integrity" => :ok, "signature" => :ok, "schema" => :ok, "references" => :ok, "evidence" => :ok, "freshness" => :ok
      )
      expect(states(passport)["signature"]).to eq(:unchecked)
      expect(passport.to_text).to include("charge once", described_class::STATEMENT, "claims to be signed with ed25519")
    end

    it "signs with ECDSA and RSA but not with weak or unknown keys" do
      [OpenSSL::PKey::EC.generate("prime256v1"), OpenSSL::PKey::RSA.new(2048)].each do |pair|
        expect(states(reopen(described_class.create([build_result]).sign(pair)), key: pair)["signature"]).to eq(:ok)
      end
      passport = described_class.create([build_result])
      expect { passport.sign(OpenSSL::PKey::RSA.new(1024)) }.to raise_error(JobGuard::ConfigurationError, /2048/)
      expect { passport.sign(OpenSSL::PKey.generate_key("X25519")) }.to raise_error(JobGuard::ConfigurationError, /supported/)
      expect { passport.sign(OpenSSL::PKey.read(key.public_to_pem)) }.to raise_error(JobGuard::ConfigurationError, /private/)
    end

    it "notices changed contents even when the digest was recomputed" do
      signed = described_class.create([build_result(:failed)]).sign(key)
      forged = reopen(signed) do |data|
        data["payload"]["summary"] = { "passed" => 1 }
        data["digest"] = JobGuard::Fingerprint.digest(data.except("digest", "signature"))
      end

      expect(states(forged, key: key)).to include("integrity" => :ok, "signature" => :failed, "references" => :failed)
      expect(states(reopen(signed) { |data| data["created_at"] = "2027-01-01T00:00:00Z" })["integrity"]).to eq(:failed)
      expect(JobGuard::Passport.exit_code(forged.verify(key: key))).to eq(1)
    end

    it "refuses the wrong key, a missing signature and a damaged signature" do
      signed = described_class.create([build_result]).sign(key)
      expect(states(signed, key: OpenSSL::PKey.generate_key("ED25519"))["signature"]).to eq(:failed)
      expect(states(signed, key: OpenSSL::PKey::RSA.new(2048))["signature"]).to eq(:failed)
      expect(states(described_class.create([build_result]), key: key)["signature"]).to eq(:failed)
      broken = reopen(signed) { |data| data["signature"]["value"] = "***" }
      expect(states(broken, key: key)["signature"]).to eq(:failed)
      expect(states(reopen(signed) { |data| data["signature"] = "yes" }, key: key)["signature"]).to eq(:failed)
    end

    it "checks references, evidence and age" do
      expect(states(described_class.create([build_result(:inconclusive)]))["evidence"]).to eq(:incomplete)
      expect(states(described_class.create([build_result(:failed)]))["evidence"]).to eq(:failed)
      expect(states(described_class.create([build_result]), max_age_days: 0)["freshness"]).to eq(:failed)
      old = described_class.create([build_result(finished_at: "2030-01-01T00:00:00Z")])
      expect(states(old)["freshness"]).to eq(:failed)
      unreadable = described_class.create([build_result(finished_at: "soon")])
      expect(states(unreadable)["freshness"]).to eq(:failed)

      flipped = reopen(described_class.create([build_result(:failed)])) { |data| data["payload"]["results"][0]["status"] = "passed" }
      expect(states(flipped)["references"]).to eq(:failed)
      gone = reopen(described_class.create([build_result])) { |data| data["payload"].delete("results") }
      expect(states(gone)["schema"]).to eq(:failed)
      repeated = reopen(described_class.create([build_result])) { |data| data["payload"]["results"] *= 2 }
      expect(states(repeated)["references"]).to eq(:failed)
    end

    it "does not certify results that contradict themselves" do
      liar = build_result(:passed, assertions: [build_assertion(2)])
      expect { described_class.create([liar]) }.to raise_error(JobGuard::ReportError, /evidence says/)
      expect { described_class.create([]) }.to raise_error(JobGuard::ReportError)
      renamed = build_result(fingerprint: { "definition" => "x" })
      expect { described_class.create([renamed]) }.to raise_error(JobGuard::ReportError, /fingerprint/)
      stranger = build_result(lineage: [lineage_entry(1, "PayJob")], timeline: [{ "event" => "x", "at_ms" => 1, "source" => "worker", "delivery" => 9 }])
      expect { described_class.create([stranger]) }.to raise_error(JobGuard::ReportError, /deliveries/)
      dirty = build_result(:passed, cleanup_complete: false)
      expect(JobGuard::Consistency.problems(dirty)).not_to be_empty
      expect(JobGuard::Consistency.problems(build_result(:passed, assertions: []))).not_to be_empty
    end

    it "reads only its own format and usable keys" do
      File.write(path("x.json"), JobGuard::Replay.export(build_result(:failed)).to_json)
      expect { described_class.read(path("x.json")) }.to raise_error(JobGuard::ReportError, /not a jobguard-passport/)
      good = described_class.create([build_result])
      expect { reopen(good) { |data| data["format_version"] = 9 } }.to raise_error(JobGuard::ReportError, /version/)
      expect { reopen(good) { |data| data["extra"] = 1 } }.to raise_error(JobGuard::ReportError, /unknown fields/)
      expect { reopen(good) { |data| data["payload"] = 1 } }.to raise_error(JobGuard::ReportError, /payload/)
      File.write(path("k.pem"), "nope")
      expect { JobGuard::Envelope.read_key(path("k.pem")) }.to raise_error(JobGuard::ConfigurationError)
      expect { JobGuard::Envelope.read_key(path("missing.pem")) }.to raise_error(JobGuard::ConfigurationError)
      File.write(path("k.pem"), key.private_to_pem(OpenSSL::Cipher.new("aes-256-cbc"), "pass"))
      expect(JobGuard::Envelope.read_key(path("k.pem"), passphrase: "pass").oid).to eq("ED25519")
      expect { JobGuard::Envelope.read_key(path("k.pem"), passphrase: "") }.to raise_error(JobGuard::ConfigurationError)
    end
  end

  describe JobGuard::Replay do
    let(:recorded) { build_result(:failed) }
    let(:definitions) { [JobGuard::Definition.new(name: "charge once", block: proc {})] }

    def replay(*answers, times: 1, record: recorded)
      described_class.new(record).run(definitions, times: times) { answers.shift }
    end

    it "tells reproduced, different and missing failures apart" do
      other = build_result(:failed, assertions: [build_assertion(0, name: "receipts")])

      expect(replay(build_result(:failed))).to have_attributes(outcome: "reproduced", exit_code: 1, precision: "same configuration")
      expect(replay(other)).to have_attributes(outcome: "different_failure", exit_code: 1)
      expect(replay(build_result)).to have_attributes(outcome: "not_reproduced", exit_code: 0)
      expect(replay(build_result(:inconclusive))).to have_attributes(outcome: "inconclusive", exit_code: 3)
      expect(replay(build_result(:unsupported))).to have_attributes(outcome: "blocked", exit_code: 2)
      expect(replay(build_result(:infrastructure_error))).to have_attributes(outcome: "blocked", exit_code: 2)
      expect(replay(build_result(:inconclusive), record: build_result(:inconclusive)).outcome).to eq("reproduced")
    end

    it "tries again until the failure shows" do
      again = replay(build_result, build_result(:failed), build_result, times: 5)
      expect(again.runs.size).to eq(2)
      expect(again.to_text).to include("run 1: not reproduced", "run 2: reproduced", "Reproduced.")
      expect(again.to_h).to include("outcome" => "reproduced", "exit_code" => 1)
    end

    it "needs every run decided and the same checks before it says the failure is gone" do
      loose = { "scenario" => "baseline", "expectations" => [] }
      other_job = recorded.definition.merge("job" => "FixedJob")

      expect(replay(build_result, build_result(:infrastructure_error), times: 2)).to have_attributes(outcome: "blocked", exit_code: 2)
      expect(replay(build_result, build_result(:inconclusive), times: 2)).to have_attributes(outcome: "inconclusive", exit_code: 3)
      expect(replay(build_result(definition: loose))).to have_attributes(outcome: "changed_definition", exit_code: 3)
      expect(replay(build_result(definition: other_job))).to have_attributes(outcome: "not_reproduced", exit_code: 0)
    end

    it "finds a scenario whose name was redacted in the report" do
      named = JobGuard::Definition.new(name: "rotate token: keeps access", block: proc {})
      masked = build_result(:failed, name: JobGuard::Redactor.scrub(named.name))
      expect(described_class.new(masked).run([named]) { build_result(:failed) }.outcome).to eq("reproduced")
    end

    it "says when the replay is only approximate" do
      moved = build_result(:failed, seed: 8, fingerprint: recorded.fingerprint.merge("environment" => "other"))
      expect(replay(moved)).to have_attributes(precision: "approximate", differences: %w[environment seed])
    end

    it "exports failures only and refuses a changed bundle" do
      expect { described_class.export(build_result) }.to raise_error(JobGuard::ReportError, /passed/)
      File.write(path("b.json"), described_class.export(recorded).to_json)
      expect(described_class.read(path("b.json")).recorded.reasons).to eq(recorded.reasons)
      rewrite(path("b.json")) { |data| data["payload"]["result"]["name"] = "x" }
      expect { described_class.read(path("b.json")) }.to raise_error(JobGuard::ReportError, /changed/)
    end

    it "runs only an unchanged scenario file from the scenario directory" do
      file = path("spec/jobguard/scenarios.rb")
      FileUtils.mkdir_p(File.dirname(file))
      File.write(file, "1")
      digest = Digest::SHA256.file(file).hexdigest
      from = ->(source, sum = digest) { described_class.new(build_result(:failed, fingerprint: { "source_path" => source, "source_digest" => sum })) }

      expect(from.call("spec/jobguard/scenarios.rb").source(workspace)).to eq(file)
      FileUtils.mkdir_p(File.join(workspace, "spec/jobguard/packs"))
      FileUtils.cp(file, File.join(workspace, "spec/jobguard/packs/payments.rb"))
      expect(from.call("spec/jobguard/packs/payments.rb").source(workspace)).to end_with("packs/payments.rb")
      generated = build_result(:failed, name: "payment [0123456789: raise once]")
      expect { described_class.export(generated) }.to raise_error(JobGuard::ReportError, /chaos --case 0123456789/)
      ["../evil.rb", "/etc/passwd", "spec/jobguard/../../x.rb", "lib/x.rb", nil, "spec/jobguard/a.rb\nx"].each do |bad|
        expect { from.call(bad).source(workspace) }.to raise_error(JobGuard::ConfigurationError, /--file/)
      end
      expect { from.call("spec/jobguard/scenarios.rb", "0" * 64).source(workspace) }.to raise_error(JobGuard::ConfigurationError, /has changed/)
      File.symlink("/etc/passwd", path("spec/jobguard/link.rb"))
      expect { from.call("spec/jobguard/link.rb").source(workspace) }.to raise_error(JobGuard::ConfigurationError, /does not exist here/)
    end

    it "takes only durations and the seed from a bundle" do
      hostile = { "timeout_seconds" => 5, "poll_interval_seconds" => "x", "settle_seconds" => -1, "allowed_hosts" => ["evil"], "worker_env" => { "A" => "b" } }
      expect(described_class.new(build_result(:failed, configuration: hostile)).settings).to eq(timeout_seconds: 5, seed: 7)
      expect { described_class.new(recorded).run([]) { nil } }.to raise_error(JobGuard::ConfigurationError, /not defined/)
    end
  end

  describe JobGuard::Badge do
    it "states scope, backend and date and never hides a failure" do
      failed = [build_result, build_result(:failed)]
      expect(described_class.new([build_result]).message).to eq("1 of 1 scenarios passed | sidekiq 8.1.8 | 2026-12-24")
      expect(described_class.new(failed).message).to start_with("1 of 2 scenarios passed, 1 failed")
      expect(described_class.new(failed).to_svg).to include(described_class::COLORS[:bad])
      expect(described_class.new([build_result, build_result(:inconclusive)]).to_svg).to include(described_class::COLORS[:open])
      hostile = build_result(adapter: "<script>\"x\"")
      expect(described_class.new([hostile]).to_svg).not_to match(/<script/)
      expect { described_class.new([]) }.to raise_error(JobGuard::ReportError)
    end
  end
end
