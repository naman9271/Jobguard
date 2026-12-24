require_relative "fixtures"

[LowPriorityRetryJob, SidekiqRetryQueueJob].each do |job|
  JobGuard.define("#{job.name} is retried on another queue") do
    order = DemoFixtures.order
    JobGuard.scenario(:retry_after_failure)
            .job(job, order.id)
            .fault(:raise_once, checkpoint: :before_perform)
            .expect("order is paid", equals: true) { order.reload.paid? }
  end
end

JobGuard.define("retry_on and backend retries add up") do
  order = DemoFixtures.order
  JobGuard.scenario(:retry_exhaustion)
          .job(DoubledRetryJob, order.id)
          .fault(:raise_always, checkpoint: :before_perform)
          .expect_attempts(2)
          .expect("order stays unpaid", equals: "pending") { order.reload.state }
end
