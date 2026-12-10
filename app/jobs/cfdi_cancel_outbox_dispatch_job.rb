class CfdiCancelOutboxDispatchJob < ApplicationJob
  queue_as :default

  BATCH_SIZE = 100

  def perform
    return :disabled unless CfdiCancelOutbox.enabled?

    pending_operations.each do |operation_id|
      begin
        next unless CfdiCancelOutbox.reserve_dispatch(operation_id) == :reserved
      rescue CfdiCancelOutbox::Error
        CfdiCancelOutbox.block_inconsistent(operation_id)
        Rails.logger.error("Cancelación CFDI bloqueada para operación #{operation_id}: estado inconsistente")
        next
      end

      raise ActiveJob::EnqueueError, I18n.t("cfdi_invoices.cancellation.enqueue_failed") unless CfdiCancelInvoiceJob.perform_later(operation_id)
    end
  end

  private

  def pending_operations
    CfdiInvoiceOperation.joins(:cfdi_invoice)
      .where(kind: :cancel, status: :pending, cfdi_invoices: { status: :cancel_pending })
      .where("EXISTS (SELECT 1 FROM cfdi_invoice_events WHERE cfdi_invoice_events.cfdi_invoice_operation_id = cfdi_invoice_operations.id AND cfdi_invoice_events.kind = ?)", "cancel_requested")
      .where("NOT EXISTS (SELECT 1 FROM cfdi_invoice_events WHERE cfdi_invoice_events.cfdi_invoice_operation_id = cfdi_invoice_operations.id AND cfdi_invoice_events.kind = ?)", "cancel_outbox_blocked")
      .where("NOT EXISTS (SELECT 1 FROM cfdi_invoice_events WHERE cfdi_invoice_events.cfdi_invoice_operation_id = cfdi_invoice_operations.id AND cfdi_invoice_events.kind = ? AND cfdi_invoice_events.created_at > ?)", "cancel_dispatch_reserved", CfdiCancelOutbox::RETRY_INTERVAL.ago)
      .order(:id).limit(BATCH_SIZE).pluck(:id)
  end
end
