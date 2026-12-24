RSpec.describe "judging recorded work" do
  let(:handle) { JobGuard::Adapters::DeliveryHandle.new(ordinal: 1, id: "root", backend_id: nil, kind: :active_job) }
  let(:events) { [] }

  def event(type, pid: 1, **data)
    events << JobGuard::Infrastructure::EventJournal::Event.new(index: events.size, type: type, at: "", pid: pid, source: "worker",
                                                                data: data.transform_keys(&:to_s))
  end

  def child(id, job, parent: "root")
    event("child_enqueued", delivery_id: id, job_class: job, parent_delivery_id: parent, queue: "q")
  end

  def start(id)
    event("attempt_started", attempt_id: "a#{id}", delivery_id: id)
  end

  def finish(id, ending = "attempt_finished")
    event(ending, attempt_id: "a#{id}", delivery_id: id)
  end

  def report(outcomes = nil, settled: true, &block)
    flow = JobGuard::Workflow.new.tap(&block)
    children = JobGuard::Children.list(events, [handle])
    session = Struct.new(:children, :deliveries, :target, :child_outcomes, :attempt_log).new(
      children, [handle], Struct.new(:class_name).new("Root"), outcomes || children.to_h { |item| [item.id, :completed] }, JobGuard::AttemptLog.new(events)
    )
    JobGuard::WorkflowReport.new(workflow: flow, session: session, settled: settled)
  end

  describe JobGuard::WorkflowReport do
    it "counts steps, and does not call a step missing while jobs are still running" do
      child("a", "Pack")
      expect(report { |flow| flow.step("Pack") }.violations).to be_empty
      expect(report { |flow| flow.step("Pack", times: 2) }.violations).to eq(["Pack was enqueued 1 time(s), expected 2"])
      expect(report(settled: false) { |flow| flow.step("Pack", times: 2) }.violations).to be_empty
      child("b", "Pack")
      expect(report(settled: false) { |flow| flow.step("Pack") }.violations).to eq(["Pack was enqueued 2 time(s), expected 1"])
      expect(report { |flow| flow.step("Pack", times: 2).step("Mail", optional: true) }.violations).to be_empty
      expect(report { |flow| flow.step("Pack", times: 3, optional: true) }.violations).to eq(["Pack was enqueued 2 time(s), expected 3"])
      expect(report { |flow| flow.step("Mail", optional: true) }.violations).to eq(["Pack was enqueued 2 time(s) but is not part of the workflow"])
    end

    it "compares how steps ended, and leaves open ones to the evidence" do
      child("a", "Pack")
      child("b", "Pack")
      ended = { "a" => :failed }
      expect(report(ended) { |flow| flow.step("Pack", times: 2) }.violations).to eq(["Pack ended as failed 1 time(s), expected completed"])
      expect(report(ended) { |flow| flow.step("Pack", times: 2, outcome: :failed) }.violations).to be_empty
      expect(report(ended) { |flow| flow.step("Pack", times: 2, outcome: :any) }.violations).to be_empty
      gone = report({ "a" => :missing, "b" => :completed }) { |flow| flow.step("Pack", times: 2, outcome: :any) }
      expect(gone.violations).to eq(["Pack disappeared 1 time(s) before it ran"])
      open = report(ended) { |flow| flow.step("Pack", times: 2) }
      expect(open.unfinished).to eq(["Pack"])
      expect(open.to_h["steps"].first).to include("observed" => 2, "outcomes" => { "failed" => 1, "unresolved" => 1 })
    end

    it "names the wrong parent, and separates it from an unknown one" do
      child("a", "Pack")
      child("b", "Mail", parent: "a")
      child("c", "Mail", parent: nil)
      found = report { |flow| flow.step("Pack").step("Mail", times: 2, from: "Root") }
      expect(found.violations).to eq(["Mail was enqueued 1 time(s) by Pack, expected Root"])
      expect(found.unknown_origins).to eq(["Mail"])
      expect(report { |flow| flow.step("Pack").step("Mail", times: 2) }.unknown_origins).to be_empty
    end

    it "wants the earlier step to be over before the later one starts" do
      child("a", "Pack")
      child("b", "Ship")
      start("a")
      start("b")
      finish("a")
      finish("b")
      early = report { |flow| flow.step("Pack").step("Ship", after: "Pack") }
      expect(early.violations).to eq(["Ship started 1 time(s) before Pack had finished"])
      expect(report { |flow| flow.step("Ship").step("Pack", after: "Ship") }.violations).to eq(["Pack started 1 time(s) before Ship had finished"])
    end

    it "accepts steps that ran in order, never ran, or follow a crashed attempt" do
      child("a", "Pack")
      child("b", "Ship")
      start("a")
      expect(report { |flow| flow.step("Pack").step("Ship", after: "Pack") }.violations).to be_empty
      event("worker_stopped", gone_pid: 1)
      start("b")
      expect(report { |flow| flow.step("Pack").step("Ship", after: "Pack") }.violations).to be_empty
      finish("b")
      child("c", "Mail")
      start("c")
      expect(report { |flow| flow.step("Pack").step("Ship").step("Mail", after: "Ship") }.violations).to be_empty
    end

    it "compares a chained job with its own ancestor only" do
      start("root")
      child("a", "Pack")
      child("b", "Pack")
      finish("root")
      start("a")
      finish("a")
      child("c", "Ship", parent: "a")
      child("d", "Ship", parent: "b")
      start("c")
      start("b")
      finish("b")
      start("d")
      flow = ->(steps) { steps.step("Pack", times: 2).step("Ship", times: 2, after: "Pack") }
      expect(report(&flow).violations.join).not_to include("Ship started 2")
      own = report { |steps| steps.step("Pack", times: 2, after: "Root").step("Ship", times: 2) }
      expect(own.violations).to eq(["Pack started 2 time(s) before Root had finished; Root enqueued it while it was still running"])
    end
  end

  describe JobGuard::Repetition do
    def repetition(**)
      log = JobGuard::AttemptLog.new(events)
      described_class.new(Struct.new(:journal, :attempts).new(Struct.new(:events).new(events), log.attempts), **)
    end

    def request(verb = "POST", path = "/charges", accepted: true)
      event("dependency_request", method: verb, path: path, accepted: accepted)
    end

    def fault(id, checkpoint, type = "raise_once")
      event("fault_triggered", attempt_id: "a#{id}", checkpoint: checkpoint, fault: type)
      finish(id, "attempt_failed")
    end

    it "counts attempts that finished or stopped at a point named as after the effect" do
      start("root")
      fault("root", "after_charge")
      expect(repetition(after: ["after_charge"]).shown?(1)).to be(false)
      start("x")
      finish("x")
      expect(repetition(after: ["after_charge"]).shown?(1)).to be(true)
      expect(repetition.shown?(1)).to be(false)
      expect(repetition.detail).to include("check.after")
    end

    %w[before_perform before_commit after_commit after_response after_lookup].each do |point|
      it "does not count an attempt that stopped at #{point}" do
        start("root")
        fault("root", point)
        start("x")
        finish("x")
        expect(repetition.shown?(1)).to be(false)
        expect(repetition.detail).to include("2 attempt(s), 1 of them")
      end
    end

    it "does not count a delayed attempt that failed for another reason" do
      start("root")
      fault("root", "after_charge", "delay")
      start("x")
      finish("x")
      expect(repetition.shown?(1)).to be(false)
    end

    it "accepts an effect that a dependency had accepted before a later attempt" do
      start("root")
      request(accepted: false)
      finish("root", "attempt_failed")
      start("x")
      request
      expect(repetition.shown?(1)).to be(false)
      finish("x", "attempt_failed")
      start("y")
      expect(repetition.shown?(1)).to be(true)
      expect(repetition(elsewhere: true).shown?(1)).to be(false)
      expect(repetition(elsewhere: true).detail).to include("check.path")
    end

    it "accepts a client that sends the same request again in one attempt" do
      start("root")
      request(accepted: false)
      request
      expect(repetition.shown?(1)).to be(false)
      request
      expect([repetition.shown?(1), repetition.shown?(2)]).to eq([true, false])
    end

    it "takes neither a lookup nor another operation for the effect" do
      start("root")
      request("GET")
      request("POST", "/login")
      finish("root", "attempt_failed")
      start("x")
      request("GET")
      request("POST", "/login")
      expect(repetition(path: "/charges").shown?(1)).to be(false)
      request
      expect(repetition.shown?(1)).to be(false)
      expect(repetition(path: "/charges").shown?(1)).to be(false)
      expect(repetition.detail).to include("check.path")
      start("y")
      expect(repetition(path: "/charges").shown?(1)).to be(true)
    end
  end
end
