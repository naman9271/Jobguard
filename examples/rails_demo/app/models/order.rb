class Order < ApplicationRecord
  has_many :receipts, dependent: :delete_all

  def reference
    "order-#{id}"
  end

  def paid?
    state == "paid"
  end
end
