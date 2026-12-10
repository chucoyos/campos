class CfdiInvoiceEvent < ApplicationRecord
  belongs_to :cfdi_invoice, inverse_of: :events
  belongs_to :cfdi_invoice_operation, inverse_of: :events, optional: true
  belongs_to :actor, class_name: "User", optional: true

  validates :kind, presence: true
  validate :operation_belongs_to_invoice

  before_update :prevent_modification
  before_destroy :prevent_modification
  after_create_commit :broadcast_documents_change, if: -> { documents_change? || email_change? }
  after_create_commit :broadcast_email_status, if: :email_change?

  private

  def documents_change?
    %w[issue_succeeded documents_sync_started documents_sync_failed documents_sync_exhausted
       documents_sync_succeeded xml_stored pdf_stored].include?(kind)
  end

  def email_change?
    %w[email_started email_succeeded email_uncertain email_disabled_before_post email_preflight_failed
       email_preflight_exhausted email_outbox_blocked email_retry_requested email_resend_requested
       email_cancel_requested].include?(kind)
  end

  def broadcast_email_status
    invoice = CfdiInvoice.find(cfdi_invoice_id)
    Turbo::StreamsChannel.broadcast_replace_to(
      "cfdi_invoice", cfdi_invoice_id,
      target: "cfdi_invoice_status",
      partial: "cfdi_invoices/live_status",
      locals: { invoice: invoice, issue_requested: invoice.events.exists?(kind: "issue_requested") }
    )
  rescue StandardError, LoadError => error
    Rails.logger.error("[CfdiInvoiceEvent] broadcast de correo falló: #{error.class}: #{error.message}")
  end

  def broadcast_documents_change
    Turbo::StreamsChannel.broadcast_replace_to(
      "cfdi_invoice", cfdi_invoice_id,
      target: "cfdi_documents_signal",
      html: '<span id="cfdi_documents_signal" hidden></span>'
    )
  rescue StandardError, LoadError => error
    Rails.logger.error("[CfdiInvoiceEvent] broadcast de documentos falló: #{error.class}: #{error.message}")
  end

  def operation_belongs_to_invoice
    return unless cfdi_invoice_operation && cfdi_invoice
    errors.add(:cfdi_invoice_operation, :invalid) unless cfdi_invoice_operation.cfdi_invoice == cfdi_invoice
  end

  def prevent_modification
    errors.add(:base, :immutable)
    throw :abort
  end
end
