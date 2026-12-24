module DemoFixtures
  module_function

  def order(state: "pending")
    Order.create!(amount_cents: 4_200, state: state)
  end

  def import(rows: 12)
    Import.create!(total_rows: rows)
  end

  def charges(order)
    FakePaymentProvider.accepted_charges_for(order.reference)
  end

  def unique_rows(import)
    import.imported_rows.distinct.count(:external_id)
  end
end
