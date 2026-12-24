class OrderStep < ApplicationRecord
  belongs_to :order

  def self.plan(order, names)
    insert_all(names.map { |name| { order_id: order.id, name: name } }, unique_by: %i[order_id name])
  end

  def self.dispatch(order)
    order.with_lock do
      where(order: order, dispatched: false).order(:id).each do |step|
        yield step.name
        step.update!(dispatched: true)
      end
    end
  end
end
