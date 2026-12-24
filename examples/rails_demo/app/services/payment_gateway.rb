require "net/http"

class PaymentGateway
  class Unavailable < StandardError; end

  def self.charge(reference:, idempotency_key:)
    uri = URI.join(ENV.fetch("PAYMENT_API_URL"), "/charges")
    request = Net::HTTP::Post.new(uri, "Content-Type" => "application/json", "Idempotency-Key" => idempotency_key)
    request.body = { reference: reference }.to_json
    response = Net::HTTP.start(uri.host, uri.port, open_timeout: 1, read_timeout: 1, max_retries: 0) { |http| http.request(request) }
    raise Unavailable, "gateway answered #{response.code}" unless response.is_a?(Net::HTTPSuccess)
  rescue Net::OpenTimeout, Net::ReadTimeout, EOFError, Errno::ECONNRESET, Errno::ECONNREFUSED => e
    raise Unavailable, e.class.name
  end
end
