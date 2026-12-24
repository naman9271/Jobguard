require_relative "fixtures"

JobGuard.pack(:payments) do |check|
  order = DemoFixtures.order
  job = ENV["DEMO_UNSAFE"] ? UnsafePaymentJob : SafePaymentJob
  check.job(job, order.id)
       .set(after_charge: "after_charge")
       .accepted { DemoFixtures.charges(order) }
       .state("paid", equals: true) { order.reload.paid? }
end
