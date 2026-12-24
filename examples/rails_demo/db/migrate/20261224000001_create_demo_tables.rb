class CreateDemoTables < ActiveRecord::Migration[8.0]
  def change
    create_table :orders do |t|
      t.string :state, null: false, default: "pending"
      t.integer :amount_cents, null: false
      t.timestamps
    end

    create_table :receipts do |t|
      t.references :order, null: false, foreign_key: true
      t.timestamps
    end

    create_table :outbox_emails do |t|
      t.references :order, null: false, foreign_key: true
      t.string :kind, null: false
      t.string :dedupe_key, null: false, index: { unique: true }
      t.timestamps
    end

    create_table :imports do |t|
      t.integer :total_rows, null: false
      t.integer :next_row, null: false, default: 1
      t.string :state, null: false, default: "pending"
      t.timestamps
    end

    create_table :imported_rows do |t|
      t.references :import, null: false, foreign_key: true
      t.integer :external_id, null: false
      t.timestamps
    end
  end
end
