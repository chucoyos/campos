require "uri"

class CfdiEmailLifecycle
  class Error < StandardError; end
  class RequesterRevoked < Error; end

  def self.check_recipient(operation_id)
    with_locked_records(operation_id) do |invoice, operation|
      next :not_pending unless pending?(invoice, operation)
      next :valid if valid_recipient?(recipient_for(invoice))

      fail_pending(invoice, operation)
      :invalid_recipient
    end
  end

  def self.claim(operation_id, summary:)
    with_locked_records(operation_id) do |invoice, operation|
      next :not_pending unless pending?(invoice, operation)
      recipient = recipient_for(invoice)
      unless valid_recipient?(recipient)
        fail_pending(invoice, operation)
        next :invalid_recipient
      end

      payload = Facturador::InvoiceEmailPayloadBuilder.call(invoice: invoice, summary: summary, recipient: recipient)
      operation.assign_attributes(request_snapshot: payload, started_at: Time.current, error_message: nil)
      operation.claim!
      invoice.events.create!(cfdi_invoice_operation: operation, kind: "email_started")
      payload
    end
  end

  def self.confirm(operation_id)
    with_locked_records(operation_id) do |invoice, operation|
      ensure_processing!(invoice, operation)
      operation.assign_attributes(response_snapshot: { "accepted" => true }, finished_at: Time.current)
      operation.succeed!
      invoice.events.create!(cfdi_invoice_operation: operation, kind: "email_succeeded")
      :sent
    end
  end

  def self.mark_uncertain(operation_id)
    with_locked_records(operation_id) do |invoice, operation|
      ensure_processing!(invoice, operation)
      operation.assign_attributes(error_message: I18n.t("cfdi_invoices.email.uncertain"), finished_at: Time.current)
      operation.mark_uncertain!
      invoice.events.create!(cfdi_invoice_operation: operation, kind: "email_uncertain")
      :uncertain
    end
  end

  def self.reject_disabled(operation_id)
    with_locked_records(operation_id) do |invoice, operation|
      ensure_processing!(invoice, operation)
      operation.assign_attributes(error_message: I18n.t("cfdi_invoices.email.disabled"), finished_at: Time.current)
      operation.fail!
      invoice.events.create!(cfdi_invoice_operation: operation, kind: "email_disabled_before_post")
    end
  end

  def self.pending?(invoice, operation)
    raise Error, I18n.t("cfdi_invoices.email.invalid_operation") unless operation.kind_email?
    return false unless invoice.emailable? && operation.status_pending?
    return false if operation.events.exists?(kind: "email_outbox_blocked")

    resend = resend?(operation)
    others = invoice.operations.where(kind: :email).where.not(id: operation.id).where.not(status: :failed)
    if cancellation?(operation)
      return false if others.where(status: %i[pending processing uncertain]).exists?

      others = others.none
    elsif resend
      others = others.where.not(status: %i[succeeded uncertain])
    end
    if !confirmed_issue?(invoice) || !operation.request_snapshot.nil? || !operation.response_snapshot.nil? ||
       operation.started_at.present? || operation.finished_at.present? || others.exists?
      raise Error, I18n.t("cfdi_invoices.email.inconsistent_operation")
    end
    if operation.attempt > 1
      requests = operation.events.where(
        kind: %w[email_retry_requested email_resend_requested email_cancel_requested]
      ).limit(2).to_a
      raise Error, I18n.t("cfdi_invoices.email.inconsistent_operation") unless requests.one? && requests.first.actor_id

      requester = User.lock.find_by(id: requests.first.actor_id)
      raise RequesterRevoked, I18n.t("cfdi_invoices.email.requester_revoked") unless requester&.admin?
    end
    true
  end

  def self.resend?(operation)
    operation.events.exists?(kind: "email_resend_requested")
  end
  private_class_method :resend?

  def self.cancellation?(operation)
    operation.events.exists?(kind: "email_cancel_requested")
  end
  private_class_method :cancellation?

  def self.confirmed_issue?(invoice)
    return false unless invoice.emailable? && invoice.uuid.is_a?(String) && CfdiInvoice::UUID_FORMAT.match?(invoice.uuid) &&
                        invoice.provider_id.to_s.match?(/\A[1-9][0-9]{0,18}\z/)

    invoice.operations.where(kind: :issue, status: :succeeded).any? do |issue|
      snapshot = issue.response_snapshot
      snapshot.is_a?(Hash) && snapshot["esValido"] == true &&
        snapshot["uuid"] == invoice.uuid && snapshot["idComprobante"] == invoice.provider_id &&
        issue.events.exists?(kind: "issue_succeeded")
    end
  end

  def self.with_locked_records(operation_id, &block)
    CfdiIssueLifecycle.with_locked_records(operation_id, &block)
  end
  private_class_method :with_locked_records

  def self.ensure_processing!(invoice, operation)
    unless operation.kind_email? && invoice.emailable? && operation.status_processing?
      raise Error, I18n.t("cfdi_invoices.email.invalid_operation")
    end
  end
  private_class_method :ensure_processing!

  def self.recipient_for(invoice)
    ClientFiscalProfile.lock.find_by(client_id: invoice.client_id)&.email
  end
  private_class_method :recipient_for

  def self.valid_recipient?(value)
    value.is_a?(String) && value.length <= 255 && value.match?(URI::MailTo::EMAIL_REGEXP) &&
      !value.match?(/[[:cntrl:];,]/)
  end
  private_class_method :valid_recipient?

  def self.fail_pending(invoice, operation)
    operation.assign_attributes(error_message: I18n.t("cfdi_invoices.email.invalid_recipient"), finished_at: Time.current)
    operation.fail_preflight!
    invoice.events.create!(cfdi_invoice_operation: operation, kind: "email_preflight_failed")
  end
  private_class_method :fail_pending
end
