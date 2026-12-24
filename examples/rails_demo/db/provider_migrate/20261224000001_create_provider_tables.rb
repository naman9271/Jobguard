class CreateProviderTables < ActiveRecord::Migration[8.0]
  def change
    create_table :payment_requests do |t|
      t.string :reference, null: false
      t.string :idempotency_key, null: false
      t.timestamps
    end

    create_table :payment_charges do |t|
      t.string :reference, null: false
      t.string :idempotency_key, null: false, index: { unique: true }
      t.integer :amount_cents, null: false
      t.timestamps
    end
  end
end
