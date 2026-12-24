require "net/http"

module EdgeCases
  class ReconcilingPaymentJob < ApplicationJob
    retry_on StandardError, wait: 1.second, attempts: 5

    def perform(order_id)
      order = Order.find(order_id)
      base = URI(ENV.fetch("PAYMENT_API_URL"))
      expect_success(Net::HTTP.get_response(URI.join(base, "/charges/#{order.reference}")))
      expect_success(Net::HTTP.post(URI.join(base, "/charges"), "{}", "Idempotency-Key" => "charge-#{order.reference}"))
      order.update!(state: "paid")
    end

    private

    def expect_success(response)
      raise "gateway answered #{response.code}" unless response.is_a?(Net::HTTPSuccess)
    end
  end
end
