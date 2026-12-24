module EdgeCases
  class RefusingPaymentJob < ApplicationJob
    class Refused < StandardError; end

    rescue_from(Refused) { Order.find(arguments.first).update!(state: "refused") }

    def perform(_order_id)
      raise Refused
    end
  end
end
