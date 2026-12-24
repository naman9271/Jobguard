class RefusedPaymentJob < ApplicationJob
  class Refused < StandardError; end

  discard_on Refused

  def perform(order_id)
    raise Refused, "order #{order_id} was refused"
  end
end
