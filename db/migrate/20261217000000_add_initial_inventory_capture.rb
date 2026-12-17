class AddInitialInventoryCapture < ActiveRecord::Migration[8.1]
  def change
    add_column :master_bls, :initial_registered_on, :date
    add_index :master_bls, :initial_registered_on
    add_column :cargo_manifests, :initial_inventory, :boolean, null: false, default: false
    add_column :cargo_manifests, :initial_inventory_completed_at, :datetime

    create_table :initial_inventory_snapshots do |t|
      t.references :record, polymorphic: true, null: false, index: { unique: true }
      t.references :created_by, null: false, foreign_key: { to_table: :users }
      t.date :source_date
      t.jsonb :details, null: false, default: {}
      t.timestamps
    end
  end
end
