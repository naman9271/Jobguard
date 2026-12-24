require "net/http"

class WebhookClient
  class Undelivered < StandardError; end

  def self.deliver(event_id:, key:)
    uri = URI.join(ENV.fetch("WEBHOOK_URL"), "/events")
    request = Net::HTTP::Post.new(uri, "Content-Type" => "application/json", "Idempotency-Key" => key)
    request.body = { event: event_id }.to_json
    response = Net::HTTP.start(uri.host, uri.port, open_timeout: 1, read_timeout: 1, max_retries: 0) { |http| http.request(request) }
    raise Undelivered, "receiver answered #{response.code}" unless response.is_a?(Net::HTTPSuccess)
  rescue Net::OpenTimeout, Net::ReadTimeout, EOFError, Errno::ECONNRESET, Errno::ECONNREFUSED => e
    raise Undelivered, e.class.name
  end
end
