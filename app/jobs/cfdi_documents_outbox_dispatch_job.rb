class CfdiDocumentsOutboxDispatchJob < ApplicationJob
  queue_as :default

  BATCH_SIZE = 100

  def perform
    return :disabled unless CfdiDocumentsOutbox.enabled?

    pending_operations.each { |operation_id| CfdiDocumentsOutbox.enqueue_now(operation_id) }
  end

  private

  def pending_operations
    CfdiInvoiceOperation.joins(:cfdi_invoice)
      .where(kind: :sync_documents, status: :pending, cfdi_invoices: { status: :issued })
      .where("EXISTS (SELECT 1 FROM cfdi_invoice_events WHERE cfdi_invoice_events.cfdi_invoice_operation_id = cfdi_invoice_operations.id AND cfdi_invoice_events.kind = ?)", "documents_sync_requested")
      .where("NOT EXISTS (SELECT 1 FROM cfdi_invoice_events WHERE cfdi_invoice_events.cfdi_invoice_operation_id = cfdi_invoice_operations.id AND cfdi_invoice_events.kind = ? AND cfdi_invoice_events.created_at > ?)", "documents_dispatch_reserved", CfdiDocumentsOutbox::RETRY_INTERVAL.ago)
      .where("NOT EXISTS (SELECT 1 FROM cfdi_invoice_events failures WHERE failures.cfdi_invoice_operation_id = cfdi_invoice_operations.id AND failures.kind = ? AND failures.created_at > ?)", "documents_sync_failed", CfdiDocumentsOutbox::RETRY_INTERVAL.ago)
      .where(<<~SQL.squish, "documents_sync_started", CfdiDocumentsOutbox::LEASE_DURATION.ago, "documents_sync_failed")
        NOT EXISTS (
          SELECT 1 FROM cfdi_invoice_events attempts
          WHERE attempts.cfdi_invoice_operation_id = cfdi_invoice_operations.id AND attempts.kind = ?
            AND attempts.created_at > ?
            AND NOT EXISTS (
              SELECT 1 FROM cfdi_invoice_events failures
              WHERE failures.cfdi_invoice_operation_id = attempts.cfdi_invoice_operation_id
                AND failures.kind = ? AND failures.id > attempts.id
            )
        )
      SQL
      .order(:id).limit(BATCH_SIZE).pluck(:id)
  end
end
