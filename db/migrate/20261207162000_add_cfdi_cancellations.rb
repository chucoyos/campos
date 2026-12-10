class AddCfdiCancellations < ActiveRecord::Migration[8.1]
  INVOICE_STATUS_CONSTRAINT = "cfdi_invoices_status_valid"
  OPERATION_KIND_CONSTRAINT = "cfdi_invoice_operations_kind_valid"

  def up
    add_column :cfdi_invoices, :cancellation_motive, :string
    add_column :cfdi_invoices, :replacement_uuid, :uuid
    add_column :cfdi_invoices, :cancelled_at, :datetime

    remove_check_constraint :cfdi_invoices, name: INVOICE_STATUS_CONSTRAINT
    add_check_constraint :cfdi_invoices,
      "status IN ('queued', 'processing', 'uncertain', 'rejected', 'issued', 'cancel_pending', 'cancelled')",
      name: INVOICE_STATUS_CONSTRAINT
    add_check_constraint :cfdi_invoices,
      "cancellation_motive IS NULL OR cancellation_motive IN ('01', '02', '03', '04')",
      name: "cfdi_invoices_cancellation_motive_valid"
    add_check_constraint :cfdi_invoices,
      "(cancellation_motive IS NULL AND replacement_uuid IS NULL) OR " \
      "(cancellation_motive = '01' AND replacement_uuid IS NOT NULL) OR " \
      "(cancellation_motive <> '01' AND replacement_uuid IS NULL)",
      name: "cfdi_invoices_replacement_uuid_valid"

    add_index :cfdi_invoices, :cancelled_at
    add_index :cfdi_invoices, :status, where: "status = 'cancel_pending'",
      name: "index_cfdi_invoices_on_pending_cancellation"

    remove_check_constraint :cfdi_invoice_operations, name: OPERATION_KIND_CONSTRAINT
    add_check_constraint :cfdi_invoice_operations, "kind IN ('issue', 'email', 'sync_documents', 'cancel')",
      name: OPERATION_KIND_CONSTRAINT
  end

  def down
    raise ActiveRecord::IrreversibleMigration,
      "Revertir cancelaciones confirmadas destruiría historial fiscal; restaura una copia de respaldo."
  end
end
