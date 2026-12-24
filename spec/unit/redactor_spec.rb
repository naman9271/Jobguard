RSpec.describe JobGuard::Redactor do
  {
    "connection URLs" => ["redis://user:hunter2@cache.internal:6379/0 down", %w[hunter2 cache.internal]],
    "postgres URLs" => ["postgresql://app:pw@db.prod/main", %w[db.prod app:pw]],
    "credentials in web URLs" => ["https://bob:s3cret@example.com/x", %w[bob s3cret]],
    "emails" => ["sent to jane.doe@example.org", %w[jane.doe@example.org]],
    "bearer tokens" => ["Authorization: Bearer abcdefghijkl", %w[abcdefghijkl]],
    "password assignments" => ["db_password=letmein ok", %w[letmein]],
    "quoted secrets" => ['{"api_key":"abc 123"}', ["abc 123"]],
    "hash style secrets" => [':client_secret => "xyzzy"', %w[xyzzy]],
    "provider keys" => ["used sk_live_abcdefghijklmnop", %w[abcdefghijklmnop]],
    "JWTs" => ["eyJhbGciOiJIUzI1.eyJzdWIiOiIxMjM0.abcdef", %w[eyJzdWIiOiIxMjM0]],
    "card numbers" => ["paid with 4242 4242 4242 4242", ["4242 4242"]]
  }.each do |name, (text, secrets)|
    it "hides #{name}" do
      clean = described_class.scrub(text)

      secrets.each { |secret| expect(clean).not_to include(secret) }
      expect(clean).to include("[REDACTED]")
    end
  end

  it "keeps ordinary text and numbers" do
    text = "expected 1 charge, observed 2 for order-1234567890123"

    expect(described_class.scrub(text)).to eq(text)
  end

  it "never mistakes a run id for a card number" do
    luhn_valid = (0..99).map { |second| format("202612240001%02d", second) }.select { |text| described_class.luhn?(text) }

    expect(luhn_valid).not_to be_empty
    expect(luhn_valid.map { |text| described_class.scrub("run #{text}-0a1b2c3d4e") }).to eq(luhn_valid.map { |text| "run #{text}-0a1b2c3d4e" })
  end

  it "hides values of secret looking environment variables wherever they appear" do
    with_env("PAYMENT_API_KEY" => "plain-looking-value") do
      expect(described_class.scrub("got plain-looking-value back")).to eq("got [REDACTED] back")
    end
  end

  it "limits length, strips control characters and survives bad encodings" do
    expect(described_class.scrub("a" * 600).length).to be < 520
    expect(described_class.scrub("a\e[31mb\u0000")).to eq("a?[31mb?")
    expect { described_class.scrub("\xFF\xFEok".b) }.not_to raise_error
  end

  it "reports scalars and hides structured values" do
    expect([1, 1.5, true, nil, "ok"].map { |value| described_class.value(value) }).to eq([1, 1.5, true, nil, "ok"])
    expect(described_class.value(Float::NAN)).to eq("NaN")
    expect(described_class.value(%w[a b])).to eq("[REDACTED] Array(2)")
    expect(described_class.value({ card: 1 })).to eq("[REDACTED] Hash(1)")
    expect(described_class.value(Object.new)).to eq("[REDACTED] Object")
  end

  it "reports symbols, times and numbers without surprises" do
    expect(described_class.value(:ok)).to eq("ok")
    expect(described_class.value(Time.utc(2026, 1, 2))).to eq("2026-01-02T00:00:00.000000Z")
    expect(described_class.value(Rational(1, 2))).to eq("1/2")
    expect(described_class.value(Class.new.new)).to eq("[REDACTED] anonymous")
    expect(described_class.deep([1.5, Float::INFINITY, Object.new])).to eq([1.5, "Infinity", "[REDACTED] Object"])
    expect(described_class.scrub("card 4242 4242 4242 4242, order 4242 4242 4242 4243")).to eq("card [REDACTED], order 4242 4242 4242 4243")
  end

  it "walks nested structures" do
    clean = described_class.deep({ a: ["x@example.com", { b: :ok }] })

    expect(clean).to eq("a" => ["[REDACTED]", { "b" => "ok" }])
  end
end
