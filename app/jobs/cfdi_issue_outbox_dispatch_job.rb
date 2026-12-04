class CfdiIssueOutboxDispatchJob < ApplicationJob
  queue_as :default

  BATCH_SIZE = 100

  def perform
    return :disabled unless CfdiIssueOutbox.enabled?

    pending_operations.each do |operation_id|
      begin
        next unless CfdiIssueOutbox.reserve_dispatch(operation_id) == :reserved
      rescue CfdiIssueOutbox::Error
        CfdiIssueOutbox.block_inconsistent(operation_id)
        Rails.logger.error("CFDI outbox bloqueado para operación #{operation_id}: estado inconsistente")
        next
      end

      raise ActiveJob::EnqueueError, I18n.t("cfdi_invoices.issue.enqueue_failed") unless CfdiIssueInvoiceJob.perform_later(operation_id)
    end
  end

  private

  def pending_operations
    CfdiInvoiceOperation.joins(:cfdi_invoice)
      .where(kind: :issue, status: :pending, cfdi_invoices: { status: :queued })
      .where("EXISTS (SELECT 1 FROM cfdi_invoice_events WHERE cfdi_invoice_events.cfdi_invoice_operation_id = cfdi_invoice_operations.id AND cfdi_invoice_events.kind = ?)", "issue_requested")
      .where("NOT EXISTS (SELECT 1 FROM cfdi_invoice_events WHERE cfdi_invoice_events.cfdi_invoice_operation_id = cfdi_invoice_operations.id AND cfdi_invoice_events.kind = ?)", "issue_outbox_blocked")
      .where("NOT EXISTS (SELECT 1 FROM cfdi_invoice_events WHERE cfdi_invoice_events.cfdi_invoice_operation_id = cfdi_invoice_operations.id AND cfdi_invoice_events.kind = ? AND cfdi_invoice_events.created_at > ?)", "issue_dispatch_reserved", CfdiIssueOutbox::RETRY_INTERVAL.ago)
      .order(:id).limit(BATCH_SIZE).pluck(:id)
  end
end
