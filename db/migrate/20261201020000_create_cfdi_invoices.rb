class CreateCfdiInvoices < ActiveRecord::Migration[8.1]
  def change
    create_table :cfdi_invoices do |t|
      t.references :client, null: false, foreign_key: true
      t.references :created_by, null: false, foreign_key: { to_table: :users }
      t.string :status, null: false, default: "queued"
      t.string :remote_status
      t.string :remote_status_code
      t.datetime :remote_status_checked_at
      t.string :uuid
      t.string :provider_id
      t.string :currency, null: false, default: "MXN"
      t.decimal :subtotal, precision: 18, scale: 2, null: false
      t.decimal :tax_amount, precision: 18, scale: 2, null: false
      t.decimal :total, precision: 18, scale: 2, null: false
      t.jsonb :receiver_snapshot, null: false, default: {}
      t.jsonb :issuer_snapshot, null: false, default: {}
      t.integer :lock_version, null: false, default: 0
      t.timestamps
    end
    add_index :cfdi_invoices, :uuid, unique: true
    add_index :cfdi_invoices, :status
    add_check_constraint :cfdi_invoices,
      "status IN ('queued', 'processing', 'uncertain', 'rejected', 'issued')",
      name: "cfdi_invoices_status_valid"
    add_check_constraint :cfdi_invoices,
      "subtotal >= 0 AND tax_amount >= 0 AND total = subtotal + tax_amount",
      name: "cfdi_invoices_amounts_valid"
    add_check_constraint :cfdi_invoices, "currency = 'MXN'", name: "cfdi_invoices_currency_valid"

    create_table :cfdi_invoice_lines do |t|
      t.references :cfdi_invoice, null: false, foreign_key: true
      t.references :service_catalog_item, null: false, foreign_key: true
      t.string :service_name, null: false
      t.string :sat_product_code, null: false
      t.string :sat_unit_code, null: false
      t.string :tax_object, null: false
      t.text :description, null: false
      t.integer :quantity, null: false
      t.decimal :unit_price, precision: 12, scale: 2, null: false
      t.decimal :subtotal, precision: 18, scale: 2, null: false
      t.decimal :tax_amount, precision: 18, scale: 2, null: false
      t.decimal :total, precision: 18, scale: 2, null: false
      t.timestamps
    end
    add_check_constraint :cfdi_invoice_lines,
      "quantity > 0 AND unit_price >= 0 AND subtotal >= 0 AND tax_amount >= 0 AND total = subtotal + tax_amount",
      name: "cfdi_invoice_lines_values_valid"
    add_check_constraint :cfdi_invoice_lines, "tax_object IN ('01', '02')",
      name: "cfdi_invoice_lines_tax_object_valid"

    create_table :cfdi_invoice_operations do |t|
      t.references :cfdi_invoice, null: false, foreign_key: true
      t.string :kind, null: false
      t.string :status, null: false, default: "pending"
      t.integer :attempt, null: false
      t.uuid :operation_key, null: false
      t.jsonb :request_snapshot
      t.jsonb :response_snapshot
      t.text :error_message
      t.datetime :started_at
      t.datetime :finished_at
      t.timestamps
    end
    add_index :cfdi_invoice_operations, :operation_key, unique: true
    add_index :cfdi_invoice_operations, [ :cfdi_invoice_id, :kind, :attempt ],
      unique: true, name: "index_cfdi_operations_on_invoice_kind_attempt"
    add_check_constraint :cfdi_invoice_operations, "attempt > 0",
      name: "cfdi_invoice_operations_attempt_valid"
    add_check_constraint :cfdi_invoice_operations, "kind IN ('issue', 'email', 'sync_documents')",
      name: "cfdi_invoice_operations_kind_valid"
    add_check_constraint :cfdi_invoice_operations,
      "status IN ('pending', 'processing', 'succeeded', 'failed', 'uncertain')",
      name: "cfdi_invoice_operations_status_valid"

    create_table :cfdi_invoice_events do |t|
      t.references :cfdi_invoice, null: false, foreign_key: true
      t.references :cfdi_invoice_operation, foreign_key: true, index: { name: "index_cfdi_events_on_operation_id" }
      t.references :actor, foreign_key: { to_table: :users }
      t.string :kind, null: false
      t.jsonb :details, null: false, default: {}
      t.timestamps
    end
  end
end
