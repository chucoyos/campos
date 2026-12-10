class CfdiEmailOutboxDispatchJob < ApplicationJob
  queue_as :default

  BATCH_SIZE = 100

  def perform
    return :disabled unless CfdiEmailOutbox.enabled?

    pending_operations.each do |operation_id|
      begin
        next unless CfdiEmailOutbox.reserve_dispatch(operation_id) == :reserved
      rescue CfdiEmailLifecycle::Error => error
        CfdiEmailOutbox.block_inconsistent(operation_id, requester_revoked: error.is_a?(CfdiEmailLifecycle::RequesterRevoked))
        Rails.logger.error("Correo CFDI bloqueado para operación #{operation_id}: estado inconsistente")
        next
      end

      unless CfdiSendInvoiceEmailJob.perform_later(operation_id)
        raise ActiveJob::EnqueueError, I18n.t("cfdi_invoices.email.enqueue_failed")
      end
    end
  end

  private

  def pending_operations
    CfdiInvoiceOperation.joins(:cfdi_invoice)
      .where(kind: :email, status: :pending, cfdi_invoices: { status: %i[issued cancelled] })
      .where("NOT EXISTS (SELECT 1 FROM cfdi_invoice_events WHERE cfdi_invoice_events.cfdi_invoice_operation_id = cfdi_invoice_operations.id AND cfdi_invoice_events.kind = ?)", "email_outbox_blocked")
      .where("NOT EXISTS (SELECT 1 FROM cfdi_invoice_events WHERE cfdi_invoice_events.cfdi_invoice_operation_id = cfdi_invoice_operations.id AND cfdi_invoice_events.kind = ? AND cfdi_invoice_events.created_at > ?)", "email_dispatch_reserved", CfdiEmailOutbox::RETRY_INTERVAL.ago)
      .order(:id).limit(BATCH_SIZE).pluck(:id)
  end
end
