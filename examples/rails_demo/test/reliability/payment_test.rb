require_relative "../test_helper"

class PaymentReliabilityTest < ActiveSupport::TestCase
  include JobGuard::MinitestAssertions

  test "charges an order once when the job is delivered twice" do
    order = DemoFixtures.order

    assert_reliable JobGuard.scenario(:duplicate_replay)
                            .job(SafePaymentJob, order.id)
                            .expect("accepted charges", equals: 1) { DemoFixtures.charges(order) }
                            .run
  end

  test "fails for a job that charges twice" do
    order = DemoFixtures.order
    result = JobGuard.scenario(:duplicate_replay)
                     .job(UnsafePaymentJob, order.id)
                     .expect("accepted charges", equals: 1) { DemoFixtures.charges(order) }
                     .run

    assert_raises(Minitest::Assertion) { assert_reliable(result) }
  end
end
