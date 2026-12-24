RSpec.describe JobGuard::Timeline do
  handle = Struct.new(:id, :ordinal)
  start = Time.utc(2026, 12, 24)

  define_method(:journal) do |*entries|
    entries.each_with_index.map do |(type, at, data), index|
      pid = data["pid"] || 10
      JobGuard::Infrastructure::EventJournal::Event.new(
        index: index, type: type, at: (start + (at / 1000.0)).iso8601(6), pid: pid, source: "worker", data: data.except("pid")
      )
    end
  end

  define_method(:timeline) do |*entries, **options|
    described_class.new(events: journal(*entries), deliveries: [handle.new("j1", 1)], children: [], started_at: start, **options)
  end

  it "links each event to what caused it" do
    list = timeline(
      ["enqueued", 0, { "delivery_id" => "j1" }], ["attempt_started", 5, { "delivery_id" => "j1", "attempt_id" => "a" }],
      ["fault_triggered", 6, { "delivery_id" => "j1", "attempt_id" => "a", "fault" => "raise_once" }],
      ["attempt_failed", 7, { "delivery_id" => "j1", "attempt_id" => "a" }], ["retry_observed", 8, { "delivery_id" => "j1" }],
      ["attempt_started", 90, { "delivery_id" => "j1", "attempt_id" => "b", "pid" => 11 }],
      ["dependency_request", 91, { "name" => "gateway" }], ["attempt_finished", 95, { "delivery_id" => "j1", "attempt_id" => "b" }]
    ).entries

    expect(list.map { |item| item["cause"] }).to eq([nil, 0, 1, 2, 3, 4, 5, 5])
    expect(list[6]).to include("link" => "inferred", "event" => "dependency_request")
    expect(list[5]).to include("process" => 2, "attempt" => 2, "delivery" => 1)
  end

  it "does not guess which of two running attempts sent a request" do
    list = timeline(
      ["attempt_started", 1, { "delivery_id" => "j1", "attempt_id" => "a" }], ["attempt_started", 2, { "delivery_id" => "j1", "attempt_id" => "b" }],
      ["dependency_request", 3, { "name" => "gateway" }]
    )
    expect(list.entries.last).not_to have_key("cause")
    expect(list.notes).to eq(["2 attempt(s) have no recorded end."])
  end

  it "keeps the recorded order when a clock jumps and says so" do
    jumped = timeline(["enqueued", 500, { "delivery_id" => "j1" }], ["attempt_started", 100, { "delivery_id" => "j1", "attempt_id" => "a" }],
                      ["attempt_started", 110, { "delivery_id" => "j1", "attempt_id" => "a" }], damaged: 2)
    expect(jumped.entries.map { |item| item["at_ms"] }).to eq([500, 100, 110])
    expect(jumped.notes.join).to include("clock went backwards 1", "recorded twice", "2 journal line(s)", "no recorded end")
  end

  it "keeps the end of a long run" do
    many = Array.new(300) { |index| ["probe_observed", index, { "name" => "p#{index}" }] }
    list = timeline(*many)
    expect(list.entries.size).to eq(described_class::LIMIT)
    expect(list.entries.last["name"]).to eq("p299")
    expect(list.notes.first).to include("200 of 300", "100 probe_observed")
  end
end
