require "json"
require "json_schemer"

RSpec.describe "result schema version 1" do
  statuses = %w[passed failed inconclusive unsupported infrastructure_error]
  fixtures = File.expand_path("../fixtures/result-v1", __dir__)

  let(:schema) { JSONSchemer.schema(JSON.parse(File.read(File.expand_path("../../schemas/result-v1.json", __dir__))), format: true) }

  it "has a stored report for every status" do
    expect(Dir.children(fixtures)).to match_array(statuses.map { |status| "#{status}.json" })
  end

  statuses.each do |status|
    it "still accepts a stored #{status} report" do
      report = JSON.parse(File.read(File.join(fixtures, "#{status}.json")))

      expect(report["status"]).to eq(status)
      expect(schema.validate(report).map { |error| error["error"] }).to be_empty
    end
  end

  it "refuses a report from another schema version" do
    report = JSON.parse(File.read(File.join(fixtures, "passed.json")))

    expect(schema.valid?(report.merge("schema_version" => 2))).to be(false)
    expect(schema.valid?(report.merge("surprise" => true))).to be(false)
  end
end
