class CfdiEmailRetry
  class Error < StandardError; end

  def self.call(invoice_id:, operation_id:, actor:)
    unless (operation_id.is_a?(String) || operation_id.is_a?(Integer)) &&
           operation_id.to_s.match?(/\A[1-9][0-9]{0,18}\z/)
      raise Error, I18n.t("cfdi_invoices.email.not_retryable")
    end

    CfdiInvoice.transaction do
      invoice = CfdiInvoice.lock.find(invoice_id)
      requester = User.lock.find_by(id: actor&.id)
      raise Error, I18n.t("cfdi_invoices.preparation.unauthorized") unless requester&.admin?

      previous = invoice.operations.lock.find_by(id: operation_id, kind: :email)
      raise Error, I18n.t("cfdi_invoices.email.not_retryable") unless retryable?(invoice, previous)

      operation = invoice.operations.create!(kind: :email, attempt: previous.attempt + 1, operation_key: SecureRandom.uuid)
      invoice.events.create!(cfdi_invoice_operation: operation, actor: requester, kind: "email_retry_requested",
                             details: { "previous_operation_id" => previous.id })
      raise Error, I18n.t("cfdi_invoices.email.not_retryable") unless CfdiEmailLifecycle.pending?(invoice, operation)

      operation
    end
  rescue CfdiEmailLifecycle::Error
    raise Error, I18n.t("cfdi_invoices.email.not_retryable"), cause: nil
  end

  def self.retryable?(invoice, previous)
    return false unless previous && previous.cfdi_invoice_id == invoice.id && CfdiEmailLifecycle.confirmed_issue?(invoice)

    operations = invoice.operations.where(kind: :email).order(:attempt).to_a
    return false unless operations.last&.id == previous.id && operations.map(&:attempt) == (1..operations.length).to_a

    operations.all? { |operation| safely_failed?(operation) }
  end

  def self.safely_failed?(operation)
    return false unless operation.status_failed? && operation.finished_at.present? && operation.response_snapshot.nil?

    events = operation.events.pluck(:kind)
    return false if (events & %w[email_uncertain email_succeeded email_outbox_blocked]).any?

    if operation.started_at.nil? && operation.request_snapshot.nil?
      !events.include?("email_started") &&
        (events.include?("email_preflight_failed") || events.include?("email_preflight_exhausted"))
    else
      operation.started_at.present? && operation.request_snapshot.is_a?(Hash) &&
        events.include?("email_started") && events.include?("email_disabled_before_post")
    end
  end
  private_class_method :safely_failed?
end
