require_relative "fixtures"

JobGuard.pack(:webhooks) do |check|
  check.job(ENV["DEMO_UNSAFE"] ? KeylessWebhookJob : WebhookJob, "event-1")
end

JobGuard.pack(:external_api) do |check|
  order = DemoFixtures.order
  check.job(GatewayPaymentJob, order.id, stable_key: ENV["DEMO_UNSAFE"].nil?)
       .set(url_variable: "PAYMENT_API_URL")
       .state("paid", equals: true) { order.reload.paid? }
end
