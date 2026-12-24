require File.join(Rails.root, "spec/jobguard/fixtures")

def paid(builder, order)
  builder.expect("accepted charges", equals: 1) { DemoFixtures.charges(order) }.expect("paid", equals: true) { order.reload.paid? }
end

JobGuard.define("job without a retry policy") do
  order = DemoFixtures.order
  JobGuard.scenario(:retry_after_failure).job(NoRetryJob, order.id).fault(:raise_once, checkpoint: :before_perform)
          .expect("state", equals: "paid") { order.reload.state }
end

JobGuard.define("checkpoint that is never reached") do
  order = DemoFixtures.order
  paid(JobGuard.scenario(:retry_after_failure).job(SafePaymentJob, order.id).fault(:raise_once, checkpoint: :typo), order)
end

JobGuard.define("broken probe") do
  order = DemoFixtures.order
  JobGuard.scenario(:baseline).job(SafePaymentJob, order.id).expect("broken", equals: 1) { raise "password=hunter2 jane@example.com" }
end

JobGuard.define("discarded job") do
  order = DemoFixtures.order
  JobGuard.scenario(:baseline).job(RefusedPaymentJob, order.id).expect_outcome(:discarded).expect("charges", equals: 0) { DemoFixtures.charges(order) }
end

JobGuard.define("manual recovery after a kill") do
  order = DemoFixtures.order
  paid(
    JobGuard.scenario(:hard_kill).job(SafePaymentJob, order.id).fault(:kill_worker, checkpoint: :after_charge)
            .recovery(:manual).expect_outcome(:completed).timeout(90),
    order
  )
end

if JobGuard.adapter_override == :sidekiq
  JobGuard.define("native baseline") do
    order = DemoFixtures.order
    paid(JobGuard.scenario(:baseline).job(NativePaymentJob, order.id), order)
  end

  JobGuard.define("native retry") do
    order = DemoFixtures.order
    paid(JobGuard.scenario(:retry_after_failure).job(NativePaymentJob, order.id).fault(:raise_once, checkpoint: :after_perform).timeout(60), order)
  end
else
  JobGuard.define("native job on the wrong backend") do
    order = DemoFixtures.order
    paid(JobGuard.scenario(:baseline).job(NativePaymentJob, order.id), order)
  end
end
