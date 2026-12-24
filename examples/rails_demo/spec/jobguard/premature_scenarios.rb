require_relative "fixtures"

JobGuard.define("job enqueued in a transaction sees committed data") do
  order = DemoFixtures.order
  JobGuard.scenario(:transaction_commit)
          .transaction { order.update!(state: "paid") }
          .job(PrematureReceiptJob, order.id)
          .expect("receipts", equals: 1) { order.receipts.count }
end

JobGuard.define("rolled back enqueue leaves nothing behind") do
  order = DemoFixtures.order
  JobGuard.scenario(:transaction_rollback)
          .transaction { order.update!(state: "paid") }
          .job(PrematureReceiptJob, order.id)
          .expect("receipts", equals: 0) { order.receipts.count }
end
