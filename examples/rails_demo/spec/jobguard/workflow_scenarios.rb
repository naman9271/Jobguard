require_relative "fixtures"

steps = lambda do |flow, root|
  flow.step PackItemJob, times: 3, from: root, uses: "parcels"
  flow.step ShipOrderJob, from: PackItemJob
  flow.concurrency 3
end

{ "careful" => FulfilOrderJob, "careless" => CarelessFulfilOrderJob }.each do |label, job|
  JobGuard.define("#{label} fulfilment runs every step once after a retry") do
    order = DemoFixtures.order
    JobGuard.scenario(:workflow)
            .job(job, order.id)
            .fault(:raise_once, checkpoint: :after_perform)
            .workflow { |flow| steps.call(flow, job) }
            .expect("parcels", equals: 3) { Parcel.where(order: order).count }
            .expect("order state", equals: "shipped") { order.reload.state }
  end
end

JobGuard.define("a packing step that fails once does not ship twice") do
  order = DemoFixtures.order
  JobGuard.scenario(:workflow)
          .job(FulfilOrderJob, order.id)
          .fault(:raise_once, checkpoint: :after_packing, job: PackItemJob)
          .workflow { |flow| steps.call(flow, FulfilOrderJob) }
          .expect("order state", equals: "shipped") { order.reload.state }
end

JobGuard.define("an undeliverable order is refunded") do
  order = Order.create!(amount_cents: ShipOrderJob::UNDELIVERABLE_CENTS)
  JobGuard.scenario(:workflow)
          .job(FulfilOrderJob, order.id)
          .expect("order state", equals: "refunded") { order.reload.state }
          .workflow do |flow|
            flow.step PackItemJob, times: 3
            flow.step ShipOrderJob, outcome: :discarded
            flow.step RefundOrderJob, from: ShipOrderJob, after: ShipOrderJob
          end
end
