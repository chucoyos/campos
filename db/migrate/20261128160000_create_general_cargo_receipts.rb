class CreateGeneralCargoReceipts < ActiveRecord::Migration[8.1]
  def up
    add_column :cargo_manifests, :general_receipt_required, :boolean, null: false, default: true

    execute <<~SQL
      UPDATE cargo_manifests
      SET general_receipt_required = false
      WHERE container_id IS NOT NULL
         OR EXISTS (
           SELECT 1 FROM cargo_items
           LEFT JOIN cargo_item_movements ON cargo_item_movements.cargo_item_id = cargo_items.id
           LEFT JOIN cargo_dispatch_allocations ON cargo_dispatch_allocations.cargo_item_id = cargo_items.id
           WHERE cargo_items.cargo_manifest_id = cargo_manifests.id
             AND (cargo_items.status <> 'captured'
                  OR cargo_items.warehouse_slot_id IS NOT NULL
                  OR cargo_item_movements.id IS NOT NULL
                  OR cargo_dispatch_allocations.id IS NOT NULL)
         )
    SQL

    create_table :general_cargo_receipts do |t|
      t.references :cargo_manifest, null: false, foreign_key: true, index: { unique: true }
      t.string :status, null: false, default: "pending"
      t.boolean :adjustment_pending, null: false, default: false
      t.datetime :confirmed_at
      t.references :confirmed_by, foreign_key: { to_table: :users }
      t.timestamps
    end
    add_check_constraint :general_cargo_receipts,
      "status IN ('pending', 'in_yard', 'confirmed', 'completed')",
      name: "general_cargo_receipts_status_valid"

    create_table :general_cargo_receipt_passes do |t|
      t.references :general_cargo_receipt, null: false, foreign_key: true, index: false
      t.references :requested_by, null: false, foreign_key: { to_table: :users }
      t.string :token, null: false
      t.string :status, null: false, default: "active"
      t.string :operator_name, null: false
      t.string :plate, null: false
      t.string :economic_number
      t.string :unit_type, null: false
      t.datetime :issued_at, null: false
      t.datetime :expires_at, null: false
      t.datetime :entered_at
      t.datetime :exit_scanned_at
      t.datetime :completed_at
      t.datetime :cancelled_at
      t.timestamps
    end
    add_index :general_cargo_receipt_passes, :general_cargo_receipt_id, name: "index_general_receipt_passes_on_receipt"
    add_index :general_cargo_receipt_passes, :general_cargo_receipt_id, unique: true,
      where: "status = 'active'", name: "index_general_receipt_passes_on_active_receipt"
    add_index :general_cargo_receipt_passes, :token, unique: true
    add_index :general_cargo_receipt_passes, [ :status, :expires_at ], name: "index_general_receipt_passes_on_status_and_expiry"
    add_check_constraint :general_cargo_receipt_passes, "status IN ('active', 'completed', 'cancelled', 'expired')",
      name: "general_cargo_receipt_passes_status_valid"
    add_check_constraint :general_cargo_receipt_passes, "unit_type IN ('sencillo', 'full')",
      name: "general_cargo_receipt_passes_unit_type_valid"

    create_table :general_cargo_receipt_discrepancies do |t|
      t.references :general_cargo_receipt, null: false, foreign_key: true, index: { name: "index_general_receipt_discrepancies_on_receipt" }
      t.references :cargo_item, foreign_key: { on_delete: :nullify }
      t.references :reported_by, null: false, foreign_key: { to_table: :users }
      t.references :resolved_by, foreign_key: { to_table: :users }
      t.text :reason, null: false
      t.datetime :resolved_at
      t.timestamps
    end
    add_index :general_cargo_receipt_discrepancies, :cargo_item_id, unique: true,
      where: "resolved_at IS NULL", name: "index_general_receipt_open_discrepancy"

    create_table :general_cargo_receipt_events do |t|
      t.references :general_cargo_receipt, null: false, foreign_key: true, index: { name: "index_general_receipt_events_on_receipt" }
      t.references :general_cargo_receipt_pass, foreign_key: true, index: { name: "index_general_receipt_events_on_pass" }
      t.references :user, null: false, foreign_key: true
      t.string :event, null: false
      t.jsonb :details, null: false, default: {}
      t.datetime :created_at, null: false
    end
  end

  def down
    drop_table :general_cargo_receipt_events
    drop_table :general_cargo_receipt_discrepancies
    drop_table :general_cargo_receipt_passes
    drop_table :general_cargo_receipts
    remove_column :cargo_manifests, :general_receipt_required
  end
end
