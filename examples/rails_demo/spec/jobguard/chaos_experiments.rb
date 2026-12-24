require_relative "fixtures"

{ "careful payment" => SafePaymentJob, "careless payment" => UnsafePaymentJob }.each do |name, job|
  JobGuard.chaos(name) do |experiment|
    order = DemoFixtures.order
    experiment.job(job, order.id)
              .checkpoints(:after_charge)
              .after(:after_charge)
              .idempotent(:payment)
              .accepted { DemoFixtures.charges(order) }
              .state("paid", equals: true) { order.reload.paid? }
  end
end
