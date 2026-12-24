RSpec.describe "Payment reliability", :jobguard do
  let(:order) { DemoFixtures.order }

  it "charges an order once when the job is delivered twice" do
    result = JobGuard.scenario(:duplicate_replay)
                     .job(SafePaymentJob, order.id)
                     .expect("accepted charges", equals: 1) { DemoFixtures.charges(order) }
                     .run

    expect(result).to be_reliable
  end

  it "notices when a job charges twice" do
    result = JobGuard.scenario(:duplicate_replay)
                     .job(UnsafePaymentJob, order.id)
                     .expect("accepted charges", equals: 1) { DemoFixtures.charges(order) }
                     .run

    expect(result).to be_failed
    expect(result.assertions.first.actual).to eq(2)
  end

  it "reads the current state even when the test looked at it before" do
    expect(DemoFixtures.charges(order)).to eq(0)
    result = JobGuard.scenario(:baseline).job(SafePaymentJob, order.id).expect("no charges", equals: 0) { DemoFixtures.charges(order) }.run

    expect(result).to be_failed
    expect(result.assertions.first.actual).to eq(1)
  end

  it "recovers when the job dies between the charge and its own bookkeeping" do
    result = JobGuard.scenario(:retry_after_failure)
                     .job(SafePaymentJob, order.id)
                     .fault(:raise_once, checkpoint: :after_charge)
                     .expect("payment requests", equals: 2) { FakePaymentProvider.requests_for(order.reference) }
                     .expect("accepted charges", equals: 1) { DemoFixtures.charges(order) }
                     .expect("order is paid", equals: true) { order.reload.paid? }
                     .run

    expect(result).to be_reliable
  end
end

RSpec.describe "Transactional examples" do
  it "refuses to run inside a transaction the worker cannot see" do
    order = DemoFixtures.order
    result = JobGuard.scenario(:baseline).job(SafePaymentJob, order.id).expect("charges", equals: 1) { DemoFixtures.charges(order) }.run

    expect(result).to be_infrastructure_error
    expect(result.reasons.first).to include("transaction is already open")
  end
end
