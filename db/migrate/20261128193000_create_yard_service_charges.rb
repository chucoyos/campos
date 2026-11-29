class CreateYardServiceCharges < ActiveRecord::Migration[8.1]
  def up
    create_table :service_catalog_items do |t|
      t.string :code, null: false
      t.string :name, null: false
      t.string :kind
      t.decimal :amount, precision: 12, scale: 2, null: false
      t.string :currency, null: false, default: "MXN"
      t.boolean :active, null: false, default: true
      t.string :sat_product_code, null: false, default: "81141601"
      t.string :sat_unit_code, null: false, default: "E48"
      t.string :tax_object, null: false, default: "02"
      t.integer :grace_days
      t.timestamps
    end
    add_index :service_catalog_items, :code, unique: true
    add_index :service_catalog_items, :kind, unique: true, where: "kind IS NOT NULL"
    add_check_constraint :service_catalog_items, "amount >= 0 AND currency = 'MXN'", name: "service_catalog_amount_currency"
    add_check_constraint :service_catalog_items,
      "kind IS NULL OR kind IN ('truck_to_yard', 'yard_to_truck', 'truck_to_truck', 'rehandle', 'storage')",
      name: "service_catalog_kind"
    add_check_constraint :service_catalog_items,
      "(kind = 'storage' AND grace_days IS NOT NULL AND grace_days >= 0) OR (kind IS DISTINCT FROM 'storage' AND grace_days IS NULL)",
      name: "service_catalog_grace_days"
    add_check_constraint :service_catalog_items,
      "sat_product_code = '81141601' AND sat_unit_code = 'E48' AND tax_object IN ('01', '02')",
      name: "service_catalog_sat_codes"

    create_table :client_service_rates do |t|
      t.references :client, null: false, foreign_key: true
      t.references :service_catalog_item, null: false, foreign_key: true, index: false
      t.decimal :amount, precision: 12, scale: 2
      t.integer :grace_days
      t.timestamps
    end
    add_index :client_service_rates, [ :client_id, :service_catalog_item_id ], unique: true, name: "index_client_service_rates_unique"
    add_index :client_service_rates, :service_catalog_item_id
    add_check_constraint :client_service_rates,
      "(amount IS NOT NULL OR grace_days IS NOT NULL) AND (amount IS NULL OR amount >= 0) AND (grace_days IS NULL OR grace_days >= 0)",
      name: "client_service_rates_valid"

    create_table :yard_storage_start_overrides do |t|
      t.references :container, null: false, foreign_key: true, index: { unique: true }
      t.references :created_by, null: false, foreign_key: { to_table: :users }
      t.date :started_on, null: false
      t.text :reason, null: false
      t.timestamps
    end

    create_table :yard_service_charges do |t|
      t.references :container_movement, null: false, foreign_key: true, index: false
      t.references :container, null: false, foreign_key: true
      t.references :client, null: false, foreign_key: true
      t.references :service_catalog_item, null: false, foreign_key: true
      t.references :yard_storage_start_override, foreign_key: true
      t.references :storage_entry_movement, foreign_key: { to_table: :container_movements }
      t.string :service_code, null: false
      t.string :service_name, null: false
      t.string :kind, null: false
      t.string :currency, null: false
      t.string :sat_product_code, null: false
      t.string :sat_unit_code, null: false
      t.string :tax_object, null: false
      t.decimal :unit_amount, precision: 12, scale: 2, null: false
      t.integer :quantity, null: false
      t.decimal :amount, precision: 12, scale: 2, null: false
      t.date :storage_start_on
      t.date :storage_end_on
      t.integer :storage_total_days
      t.integer :storage_grace_days
      t.timestamps
    end
    add_index :yard_service_charges, [ :container_movement_id, :kind ], unique: true, name: "index_yard_service_charges_on_movement_and_kind"
    add_check_constraint :yard_service_charges, "unit_amount >= 0 AND amount >= 0 AND quantity > 0", name: "yard_service_charges_amounts"
    add_check_constraint :yard_service_charges,
      "(kind = 'storage' AND storage_start_on IS NOT NULL AND storage_end_on IS NOT NULL AND storage_total_days IS NOT NULL AND storage_total_days > 0 AND storage_grace_days IS NOT NULL AND storage_grace_days >= 0 AND ((storage_entry_movement_id IS NOT NULL)::integer + (yard_storage_start_override_id IS NOT NULL)::integer = 1)) OR " \
      "(kind <> 'storage' AND storage_start_on IS NULL AND storage_end_on IS NULL AND storage_total_days IS NULL AND storage_grace_days IS NULL AND yard_storage_start_override_id IS NULL AND storage_entry_movement_id IS NULL)",
      name: "yard_service_charges_storage_details"

    execute <<~SQL
      INSERT INTO service_catalog_items
        (code, name, kind, amount, currency, active, sat_product_code, sat_unit_code, tax_object, grace_days, created_at, updated_at)
      VALUES
        ('camion_piso', 'Camión-piso', 'truck_to_yard', 100, 'MXN', TRUE, '81141601', 'E48', '02', NULL, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP),
        ('piso_camion', 'Piso-camión', 'yard_to_truck', 100, 'MXN', TRUE, '81141601', 'E48', '02', NULL, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP),
        ('camion_camion', 'Camión-camión', 'truck_to_truck', 100, 'MXN', TRUE, '81141601', 'E48', '02', NULL, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP),
        ('reacomodo', 'Reacomodo', 'rehandle', 100, 'MXN', TRUE, '81141601', 'E48', '02', NULL, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP),
        ('almacenaje', 'Almacenaje', 'storage', 100, 'MXN', TRUE, '81141601', 'E48', '02', 7, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)
    SQL
  end

  def down
    drop_table :yard_service_charges
    drop_table :yard_storage_start_overrides
    drop_table :client_service_rates
    drop_table :service_catalog_items
  end
end
