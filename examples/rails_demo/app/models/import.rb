class Import < ApplicationRecord
  BATCH_SIZE = 5

  has_many :imported_rows, dependent: :delete_all

  def batches_from(first)
    (first..total_rows).each_slice(BATCH_SIZE)
  end
end
