require File.join(Rails.root, "spec/jobguard/fixtures")

JobGuard.define("rolled back but rerouted") do
  order = DemoFixtures.order
  JobGuard.scenario(:transaction_rollback)
          .transaction { order.update!(state: "paid") }
          .job(ReroutedReceiptJob, order.id)
          .expect("receipts", equals: 0) { order.receipts.count }
end
