class CfdiInvoiceEvent < ApplicationRecord
  belongs_to :cfdi_invoice, inverse_of: :events
  belongs_to :cfdi_invoice_operation, inverse_of: :events, optional: true
  belongs_to :actor, class_name: "User", optional: true

  validates :kind, presence: true
  validate :operation_belongs_to_invoice

  before_update :prevent_modification
  before_destroy :prevent_modification
  after_create_commit :broadcast_documents_change, if: :documents_change?

  private

  def documents_change?
    %w[issue_succeeded documents_sync_started documents_sync_failed documents_sync_exhausted
       documents_sync_succeeded xml_stored pdf_stored].include?(kind)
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
