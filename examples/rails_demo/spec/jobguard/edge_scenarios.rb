require_relative "fixtures"

following = lambda do |name, job, *args, times: nil, &steps|
  JobGuard.define(name) do
    order = DemoFixtures.order
    scenario = JobGuard.scenario(:workflow).job(job, *(args.any? ? args : [order.id])).workflow(&steps)
    scenario.fault(:raise_times, checkpoint: :before_commit, times: times) if times
    scenario.expect("order exists", equals: true) { Order.exists?(order.id) }
  end
end

following.call("enqueues that were rolled back do not count", FulfilOrderJob, times: 2) do |flow|
  flow.step(PackItemJob, times: 3).step(ShipOrderJob)
end

following.call("a job enqueued by another thread is followed", EdgeCases::ThreadParentJob) do |flow|
  flow.step(PackItemJob, from: EdgeCases::ThreadParentJob).step(ShipOrderJob, optional: true)
end

following.call("a job enqueued by another thread cannot hide", EdgeCases::ThreadParentJob) { |flow| flow.forbid(PackItemJob) }

if JobGuard.configuration.adapter == :good_job
  following.call("the callback of a batch is followed", EdgeCases::BatchParentJob) do |flow|
    flow.step(EdgeCases::NothingJob, from: EdgeCases::BatchParentJob).step(EdgeCases::BatchDoneJob)
  end
end

if JobGuard.configuration.adapter == :sidekiq
  JobGuard.define("native jobs are followed through every way to enqueue them") do
    JobGuard.scenario(:workflow).job(EdgeCases::NativeParentJob).expect("ran", equals: 1, &:delivery_count).workflow do |flow|
      flow.step(EdgeCases::NativeChildJob, times: 3, from: EdgeCases::NativeParentJob).step(EdgeCases::NothingJob)
    end
  end
end
