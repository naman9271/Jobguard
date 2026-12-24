require_relative "fixtures"

JobGuard.define("payment survives a failure before every commit") do
  order = DemoFixtures.order
  JobGuard.scenario(:fault_injection)
          .job(SafePaymentJob, order.id)
          .fault(:raise_once, checkpoint: :before_commit)
          .fault(:delay, checkpoint: :before_transaction, seconds: 0.2)
          .fault(:raise_once, checkpoint: :after_charge)
          .idempotent(:payment) do |check|
            check.after(:after_charge)
            check.accepted { DemoFixtures.charges(order) }
            check.requests { FakePaymentProvider.requests_for(order.reference) }
            check.state("paid", equals: true) { order.reload.paid? }
          end
end

{ "stable" => true, "random" => false }.each do |label, stable|
  JobGuard.define("a #{label} key after the gateway accepted the charge") do
    order = DemoFixtures.order
    JobGuard.scenario(:fault_injection)
            .job(GatewayPaymentJob, order.id, stable_key: stable)
            .fault(:raise_once, checkpoint: :after_response, error: PaymentGateway::Unavailable)
            .dependency(env: "PAYMENT_API_URL", plan: [:ok], name: "payment-provider")
            .idempotent(:payment) do |check|
              check.state("paid", equals: true) { order.reload.paid? }
            end
  end
end

JobGuard.define("two deliveries at once and a failure charge once") do
  order = DemoFixtures.order
  JobGuard.scenario(:fault_injection)
          .job(SafePaymentJob, order.id)
          .fault(:raise_once, checkpoint: :after_charge)
          .deliveries(2, concurrent: true)
          .idempotent(:payment) do |check|
            check.after(:after_charge)
            check.accepted { DemoFixtures.charges(order) }
            check.state("paid", equals: true) { order.reload.paid? }
          end
end
