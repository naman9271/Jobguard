require_relative "fixtures"

JobGuard.define("baseline: payment is taken once") do
  order = DemoFixtures.order
  JobGuard.scenario(:baseline)
          .job(SafePaymentJob, order.id)
          .expect("accepted charges", equals: 1) { DemoFixtures.charges(order) }
          .expect("order is paid", equals: true) { order.reload.paid? }
end

JobGuard.define("duplicate delivery charges once") do
  order = DemoFixtures.order
  JobGuard.scenario(:duplicate_replay)
          .job(SafePaymentJob, order.id)
          .expect("payment requests", equals: 2) { FakePaymentProvider.requests_for(order.reference) }
          .expect("accepted charges", equals: 1) { DemoFixtures.charges(order) }
end

JobGuard.define("retry after the charge keeps one charge") do
  order = DemoFixtures.order
  JobGuard.scenario(:retry_after_failure)
          .job(SafePaymentJob, order.id)
          .fault(:raise_once, checkpoint: :after_charge)
          .expect("accepted charges", equals: 1) { DemoFixtures.charges(order) }
          .expect("order is paid", equals: true) { order.reload.paid? }
end

JobGuard.define("concurrent delivery creates one receipt") do
  order = DemoFixtures.order
  JobGuard.scenario(:concurrent_replay)
          .job(LockedReceiptJob, order.id)
          .fault(:barrier, checkpoint: :before_lock)
          .expect("receipts", equals: 1) { order.receipts.count }
end

JobGuard.define("deferred job sees committed data") do
  order = DemoFixtures.order
  JobGuard.scenario(:transaction_commit)
          .transaction { order.update!(state: "paid") }
          .job(DeferredReceiptJob, order.id)
          .expect("receipts", equals: 1) { order.receipts.count }
end

JobGuard.define("rolled back enqueue leaves nothing behind") do
  order = DemoFixtures.order
  JobGuard.scenario(:transaction_rollback)
          .transaction { order.update!(state: "paid") }
          .job(DeferredReceiptJob, order.id)
          .expect("receipts", equals: 0) { order.receipts.count }
end

JobGuard.define("interrupted import resumes without duplicates") do
  import = DemoFixtures.import
  JobGuard.scenario(:worker_interrupt)
          .job(ResumableImportJob, import.id)
          .fault(:terminate_worker, checkpoint: :after_batch_commit)
          .recovery(:manual)
          .expect("imported rows", equals: 12) { import.imported_rows.count }
          .expect("unique rows", equals: 12) { DemoFixtures.unique_rows(import) }
end

JobGuard.define("killed import never duplicates rows") do
  import = DemoFixtures.import
  JobGuard.scenario(:hard_kill)
          .job(ResumableImportJob, import.id)
          .fault(:kill_worker, checkpoint: :after_batch_commit)
          .timeout(90)
          .expect("duplicate rows", equals: 0) { import.imported_rows.count - DemoFixtures.unique_rows(import) }
end

JobGuard.define("retries stop after three attempts") do
  order = DemoFixtures.order
  JobGuard.scenario(:retry_exhaustion)
          .job(LimitedRetryJob, order.id)
          .fault(:raise_always, checkpoint: :before_update)
          .expect_attempts(3)
          .expect("order stays unpaid", equals: "pending") { order.reload.state }
end

JobGuard.define("gateway outage ends with one charge") do
  order = DemoFixtures.order
  JobGuard.scenario(:dependency_failure)
          .job(GatewayPaymentJob, order.id)
          .dependency(env: "PAYMENT_API_URL", plan: [503, :accept_then_drop, :ok])
          .expect("accepted charges", equals: 1, &:accepted_effects)
          .expect("order is paid", equals: true) { order.reload.paid? }
end

JobGuard.define("fulfilment runs every step once") do
  order = DemoFixtures.order
  JobGuard.scenario(:workflow)
          .job(FulfilOrderJob, order.id)
          .expect("order state", equals: "shipped") { order.reload.state }
          .workflow do |flow|
            flow.step PackItemJob, times: 3, from: FulfilOrderJob
            flow.step ShipOrderJob, from: PackItemJob, after: FulfilOrderJob
          end
end

JobGuard.define("payment survives a failure and a second delivery") do
  order = DemoFixtures.order
  JobGuard.scenario(:fault_injection)
          .job(SafePaymentJob, order.id)
          .fault(:raise_once, checkpoint: :after_charge)
          .deliveries(2)
          .idempotent(:payment) do |check|
            check.after(:after_charge)
            check.accepted { DemoFixtures.charges(order) }
            check.state("paid", equals: true) { order.reload.paid? }
          end
end
