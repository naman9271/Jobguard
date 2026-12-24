class FakePaymentProvider
  def self.charge(reference:, amount_cents:, idempotency_key:)
    PaymentRequest.create!(reference: reference, idempotency_key: idempotency_key)
    PaymentCharge.insert_all(
      [{ reference: reference, idempotency_key: idempotency_key, amount_cents: amount_cents }],
      unique_by: :idempotency_key
    )
    PaymentCharge.find_by!(idempotency_key: idempotency_key)
  end

  def self.requests_for(reference)
    PaymentRequest.where(reference: reference).count
  end

  def self.accepted_charges_for(reference)
    PaymentCharge.where(reference: reference).count
  end
end
