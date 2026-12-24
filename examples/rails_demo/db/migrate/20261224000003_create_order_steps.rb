class CreateOrderSteps < ActiveRecord::Migration[8.0]
  def change
    create_table :order_steps do |t|
      t.references :order, null: false, foreign_key: true
      t.string :name, null: false
      t.boolean :dispatched, null: false, default: false
      t.timestamps
      t.index %i[order_id name], unique: true
    end

    create_table :parcels do |t|
      t.references :order, null: false, foreign_key: true
      t.integer :item, null: false
      t.timestamps
      t.index %i[order_id item], unique: true
    end
  end
end
