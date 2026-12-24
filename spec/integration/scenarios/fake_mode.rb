if Sidekiq.respond_to?(:testing!)
  Sidekiq.testing!(:fake)
else
  require "sidekiq/testing"
  Sidekiq::Testing.fake!
end

JobGuard.define("fake mode") do
  order = Order.create!(amount_cents: 1)
  JobGuard.scenario(:baseline).job(SafePaymentJob, order.id).expect("always true", equals: 1) { 1 }
end
