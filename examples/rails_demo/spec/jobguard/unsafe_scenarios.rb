require_relative "fixtures"

JobGuard.define("duplicate delivery charges once") do
  order = DemoFixtures.order
  JobGuard.scenario(:duplicate_replay)
          .job(UnsafePaymentJob, order.id)
          .expect("payment requests", equals: 2) { FakePaymentProvider.requests_for(order.reference) }
          .expect("accepted charges", equals: 1) { DemoFixtures.charges(order) }
end

JobGuard.define("retry after the charge keeps one charge") do
  order = DemoFixtures.order
  JobGuard.scenario(:retry_after_failure)
          .job(UnsafePaymentJob, order.id)
          .fault(:raise_once, checkpoint: :after_charge)
          .expect("accepted charges", equals: 1) { DemoFixtures.charges(order) }
          .expect("order is paid", equals: true) { order.reload.paid? }
end

JobGuard.define("concurrent delivery creates one receipt") do
  order = DemoFixtures.order
  JobGuard.scenario(:concurrent_replay)
          .job(RacyReceiptJob, order.id)
          .fault(:barrier, checkpoint: :after_lookup)
          .expect("receipts", equals: 1) { order.receipts.count }
end

JobGuard.define("interrupted import resumes without duplicates") do
  import = DemoFixtures.import
  JobGuard.scenario(:worker_interrupt)
          .job(RestartingImportJob, import.id)
          .fault(:terminate_worker, checkpoint: :after_batch_commit)
          .recovery(:manual)
          .expect("imported rows", equals: 12) { import.imported_rows.count }
end

JobGuard.define("gateway outage ends with one charge") do
  order = DemoFixtures.order
  JobGuard.scenario(:dependency_failure)
          .job(GatewayPaymentJob, order.id, stable_key: false)
          .dependency(env: "PAYMENT_API_URL", plan: [503, :accept_then_drop, :ok])
          .expect("accepted charges", equals: 1, &:accepted_effects)
end
