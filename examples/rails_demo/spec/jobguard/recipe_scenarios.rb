require_relative "fixtures"

{ "careful" => ConfirmationEmailJob, "careless" => RepeatedEmailJob }.each do |label, job|
  JobGuard.define("#{label} email is sent once") do
    order = DemoFixtures.order
    JobGuard.scenario(:retry_after_failure)
            .job(job, order.id)
            .fault(:raise_once, checkpoint: :after_perform)
            .expect("emails in the outbox", equals: 1) { OutboxEmail.where(order: order).count }
  end
end

{ "careful" => WebhookJob, "careless" => KeylessWebhookJob }.each do |label, job|
  JobGuard.define("#{label} webhook has one effect") do
    JobGuard.scenario(:dependency_failure)
            .job(job, "event-#{SecureRandom.hex(4)}")
            .dependency(env: "WEBHOOK_URL", plan: %i[accept_then_drop ok])
            .expect("requests", equals: 2, &:request_count)
            .expect("accepted events", equals: 1, &:accepted_effects)
  end
end
