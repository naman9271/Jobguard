require "rexml/document"

RSpec.describe JobGuard::Reporters do
  def result(status, **changes)
    JobGuard::Result.new(
      run_id: "20261224000000-0123456789", name: "charge <once> & \"only\"", scenario: "baseline", catalogue_id: "S01", job_class: "PayJob",
      argument_count: 1, mode: "real_worker", adapter: { "name" => "sidekiq", "version" => "8", "edition" => "oss" },
      environment: {}, configuration: {}, status: status, job_outcome: :completed, expected_outcome: :completed, optional: false,
      seed: 1, started_at: "2026-12-24T00:00:00Z", finished_at: "2026-12-24T00:00:01Z", duration_ms: 1250, requirements: [], facts: {},
      deliveries: 1, attempts: 1, cleanup_complete: true, assertions: [], violations: [], limitations: [], errors: [], timeline: [], **changes
    )
  end

  def assertion(actual)
    JobGuard::Assertions::Assertion.new(name: "charges", comparator: :equals, expected: 1, actual: actual, passed: actual == 1)
  end

  let(:results) do
    [
      result(:passed), result(:failed, assertions: [assertion(2)]), result(:inconclusive),
      result(:unsupported, optional: true), result(:unsupported),
      result(:infrastructure_error, errors: [{ "category" => "infrastructure", "class" => "X", "message" => "<script>alert(1)</script> bob@example.com" }])
    ]
  end

  it "maps statuses to JUnit without turning gaps into passes" do
    suite = REXML::Document.new(described_class.render("junit", results)).elements["testsuites/testsuite"]

    expect(suite.attributes.to_h { |name, attribute| [name, attribute.to_s] }).to include("tests" => "6", "failures" => "1", "errors" => "3", "skipped" => "1")
    expect(suite.elements.to_a("testcase").map { |test| test.elements.to_a.first&.name }).to eq([nil, "failure", "error", "skipped", "error", "error"])
    expect(suite.elements["testcase"].attributes["name"]).to eq("charge <once> & \"only\"")
  end

  it "produces valid XML from hostile text" do
    xml = described_class.render("junit", [result(:failed, name: "a\u0001]]><x>", violations: ["\u{1F4A5} </failure>\u0000"])])

    expect { REXML::Document.new(xml) }.not_to raise_error
  end

  it "escapes and redacts the HTML report and loads nothing remote" do
    html = described_class.render("html", results)

    expect(html).to include("&lt;script&gt;alert(1)&lt;/script&gt;", "charge &lt;once&gt;", "default-src &#39;none&#39;").or include("default-src 'none'")
    expect(html).not_to match(/<script|bob@example\.com|src=|href=|https?:/)
  end

  it "explains each status in text" do
    text = described_class.render("text", results)

    expect(text).to include("FAIL charges: expected 1, observed 2", "this is not a pass", "skipped, marked optional", "says nothing about the job")
    expect(text).to include("6 scenario(s): 1 passed, 1 failed, 1 inconclusive, 2 unsupported, 1 infrastructure error")
    expect(text).not_to include("bob@example.com")
  end

  it "shows facts and missing evidence in every readable format" do
    missing = [JobGuard::Evidence::Requirement.new(name: "retry", satisfied: false, detail: "token=abcdef"),
               JobGuard::Evidence::Requirement.new(name: "pickup", satisfied: false, detail: nil)]
    facts = { "retry_mechanism" => nil, "worker_exit" => { "signal" => 9, "exit_status" => nil }, "topology" => "shared" }
    gaps = [result(:inconclusive, requirements: missing, facts: facts)]
    text = described_class.render("text", gaps)

    expect(text).to include("Retry mechanism: unknown", "Worker exit: signal=9\n", "Topology: shared")
    expect(text).to include("missing evidence: retry (", "missing evidence: pickup\n")
    expect(text).not_to include("abcdef")
    expect(described_class.render("html", gaps)).to include("pickup").and(satisfy { |html| !html.include?("abcdef") })
  end

  it "draws attempts, workflows, idempotency and connections without letting text become markup" do
    evil = "<img src=x onerror=alert(1)>"
    events = [
      { "seq" => 0, "event" => "attempt_started", "at_ms" => 0, "source" => "worker", "process" => 1, "delivery" => 1, "attempt" => 1 },
      { "seq" => 1, "event" => "fault_triggered", "at_ms" => 5, "source" => "worker", "attempt" => 1, "checkpoint" => evil, "cause" => 0,
        "link" => "observed" },
      { "seq" => 2, "event" => "attempt_failed", "at_ms" => 9, "source" => "worker", "attempt" => 1 },
      { "seq" => 3, "event" => "attempt_started", "at_ms" => 30, "source" => "worker", "attempt" => 2 }
    ]
    html = described_class.render("html", [
                                    build_result(:failed, timeline: events, timeline_notes: [evil], lineage: [lineage_entry(1, evil, queue: evil)],
                                                          workflow: workflow_section({ evil => [1, 2] }, unexpected: { evil => 1 }),
                                                          idempotency: { "kind" => evil, "verdict" => "duplicated", "accepted" => 2 })
                                  ])

    expect(html).to include('class="bar failed"', 'class="bar open"', 'class="mark"', "Idempotency (&lt;img", "not part of the workflow",
                            "Connections between jobs")
    expect(html).not_to match(/<img|<script|src="|href=|https?:/)
    expect(html.scan(/(?:x|cx|width)="(-?[\d.]+)"/).flatten.map(&:to_f)).to all(be >= 0)
  end

  it "refuses unknown formats and statuses" do
    expect { described_class.render("pdf", []) }.to raise_error(JobGuard::ConfigurationError)
    expect { result(:great) }.to raise_error(ArgumentError)
  end
end
