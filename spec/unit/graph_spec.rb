RSpec.describe JobGuard::Graph do
  let(:workflow) do
    build_result(
      job_class: "OrderJob", lineage: [lineage_entry(1, "OrderJob"), lineage_entry(2, "PackJob", parent: 1), lineage_entry(3, "ShipJob", parent: 2)],
      workflow: workflow_section({ "PackJob" => [3, 2], "ShipJob" => [1, 2, { "completed" => 1, "failed" => 1 }] }),
      dependencies: [{ "name" => "carrier", "requests" => 2, "failed" => 1, "accepted" => 1, "effects" => 1, "distinct_keys" => 1 }],
      timeline: [
        { "seq" => 4, "event" => "attempt_started", "at_ms" => 1, "source" => "worker", "delivery" => 3 },
        { "seq" => 5, "event" => "dependency_request", "at_ms" => 2, "source" => "runner", "name" => "carrier", "cause" => 4, "link" => "inferred" }
      ],
      definition: { "expectations" => [], "workflow" => {
        "steps" => [{ "job" => "ShipJob", "after" => ["PackJob"], "from" => ["PackJob"], "uses" => ["parcels"] }]
      } }
    )
  end

  it "separates observed, inferred and declared connections" do
    edges = described_class.new([workflow]).edges.to_h { |edge| [[edge.from, edge.type, edge.to], edge.basis] }

    expect(edges).to include(
      %w[OrderJob enqueues PackJob] => "observed", %w[PackJob enqueues ShipJob] => "observed", %w[ShipJob calls carrier] => "inferred",
      %w[ShipJob uses parcels] => "declared", %w[PackJob precedes ShipJob] => "declared", %w[PackJob queued_on default] => "observed"
    )
  end

  it "survives cycles and finds shared resources" do
    loop_result = build_result(job_class: "A", lineage: [lineage_entry(1, "A"), lineage_entry(2, "B", parent: 1), lineage_entry(3, "A", parent: 2)])
    graph = described_class.new([loop_result])

    expect(graph.cycles).to eq(%w[A B])
    expect(graph.shared).to eq([{ "name" => "default", "type" => "queue", "jobs" => %w[A B] }])
    expect(JobGuard::Impact.new([loop_result], "A").transitive.map { |item| item["job"] }).to eq(["B"])
    expect(graph.to_text).to include("cycle through A, B", "shared queue default")
  end

  it "quotes hostile names in Graphviz output" do
    dot = described_class.new([build_result(job_class: "A", lineage: [lineage_entry(1, "A", queue: "x\"];\nevil [\\")])]).to_dot
    expect(dot).to include('"x\\"]; evil [\\\\"')
    expect(dot.lines.grep(/^evil/)).to be_empty
  end

  it "follows a failing dependency to every job behind it" do
    impact = JobGuard::Impact.new([workflow], "carrier")

    expect(impact.direct).to eq([{ "job" => "ShipJob", "basis" => "inferred" }])
    expect(impact.transitive).to eq([])
    expect(impact.consequences.map { |item| item["kind"] }).to contain_exactly("duplicate_execution", "incomplete")
    upstream = JobGuard::Impact.new([workflow], "OrderJob")
    expect(upstream.transitive.map do |item|
      [item["path"], item["basis"]]
    end).to eq([[%w[OrderJob PackJob], "observed"], [%w[OrderJob PackJob ShipJob], "observed"]])
    expect(upstream.consequences.map { |item| item["kind"] }).to include("missing_execution")
    expect(upstream.to_text).to include("OrderJob -> PackJob -> ShipJob", "PackJob ran 2 of 3")
    expect { JobGuard::Impact.new([workflow], "nothing") }.to raise_error(JobGuard::ConfigurationError, /carrier/)
  end

  it "reports lost jobs and duplicate effects" do
    lost = build_result(:failed, job_outcome: "lost", idempotency: { "kind" => "payment", "duplicates" => 1 }, lineage: [lineage_entry(1, "PayJob")])
    details = JobGuard::Impact.new([lost], "default").consequences.map { |item| item["detail"] }
    expect(details).to eq(["1 duplicate payment effect(s)", "PayJob ended as lost"])
  end
end
