require_relative "fixtures"

JobGuard.define("a lookup before the charge is not a second charge") do
  order = DemoFixtures.order
  JobGuard.scenario(:dependency_failure)
          .job(EdgeCases::ReconcilingPaymentJob, order.id)
          .dependency(env: "PAYMENT_API_URL", plan: %i[ok accept_then_drop ok])
          .idempotent(:payment) { |check| check.state("paid", equals: true) { order.reload.paid? } }
end

%i[after_lookup after_charge].each do |point|
  JobGuard.define("a careless job stopped at #{point}") do
    order = DemoFixtures.order
    JobGuard.scenario(:retry_after_failure)
            .job(EdgeCases::LookupPaymentJob, order.id)
            .fault(:raise_once, checkpoint: point)
            .idempotent(:payment) do |check|
              check.accepted { DemoFixtures.charges(order) }
              check.requests { FakePaymentProvider.requests_for(order.reference) }
              check.state("paid", equals: true) { order.reload.paid? }
            end
  end
end

JobGuard.define("a job that handles its own error has completed") do
  order = DemoFixtures.order
  JobGuard.scenario(:baseline).job(EdgeCases::RefusingPaymentJob, order.id).expect("refused", equals: "refused") { order.reload.state }
end

if JobGuard.configuration.adapter == :sidekiq
  JobGuard.define("a job ID in the arguments of another job") do
    order = DemoFixtures.order
    JobGuard.scenario(:baseline).job(EdgeCases::NativeAuditJob, order.id).expect("paid", equals: true) { order.reload.paid? }
  end

  JobGuard.define("an iterable job that was interrupted did not fail") do
    import = DemoFixtures.import(rows: 6)
    JobGuard.scenario(:worker_interrupt)
            .job(EdgeCases::IterableImportJob, import.id)
            .fault(:terminate_worker, checkpoint: :after_row, drain: true)
            .expect("rows", equals: 6) { DemoFixtures.unique_rows(import) }
            .expect("failed attempts", equals: 0, &:failed_attempt_count)
  end
end
