class CfdiEmailResend
  class Error < StandardError; end

  ACTIVE_STATUSES = %i[pending processing uncertain].freeze

  def self.call(invoice_id:, actor:)
    CfdiInvoice.transaction do
      invoice = CfdiInvoice.lock.find(invoice_id)
      requester = User.lock.find_by(id: actor&.id)
      raise Error, I18n.t("cfdi_invoices.preparation.unauthorized") unless requester&.admin?
      raise Error, I18n.t("cfdi_invoices.email.resend_not_allowed") unless resendable?(invoice)

      attempt = invoice.operations.where(kind: :email).maximum(:attempt).to_i + 1
      operation = invoice.operations.create!(kind: :email, attempt: attempt, operation_key: SecureRandom.uuid)
      invoice.events.create!(cfdi_invoice_operation: operation, actor: requester, kind: "email_resend_requested")
      raise Error, I18n.t("cfdi_invoices.email.resend_not_allowed") unless CfdiEmailLifecycle.pending?(invoice, operation)

      operation
    end
  rescue CfdiEmailLifecycle::Error
    raise Error, I18n.t("cfdi_invoices.email.resend_not_allowed"), cause: nil
  end

  def self.resendable?(invoice)
    CfdiEmailOutbox.enabled? && invoice.status_issued? && CfdiEmailLifecycle.confirmed_issue?(invoice) &&
      invoice.operations.where(kind: :email, status: ACTIVE_STATUSES).none?
  end
end
