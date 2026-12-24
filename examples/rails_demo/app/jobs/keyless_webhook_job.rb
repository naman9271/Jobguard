class KeylessWebhookJob < ApplicationJob
  retry_on WebhookClient::Undelivered, wait: 1.second, attempts: 5

  def perform(event_id)
    WebhookClient.deliver(event_id: event_id, key: SecureRandom.uuid)
  end
end
