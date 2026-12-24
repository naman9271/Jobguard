class OutboxEmail < ApplicationRecord
  belongs_to :order
end
