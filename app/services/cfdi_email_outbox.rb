class CfdiEmailOutbox
  MAX_PREFLIGHT_ATTEMPTS = 3
  RETRY_INTERVAL = 2.minutes

  def self.enabled?
    %w[FACTURADOR_EMAIL_OUTBOX_ENABLED FACTURADOR_EMAIL_ENABLED FACTURADOR_EMAIL_CONTRACT_VALIDATED]
      .all? { |name| ENV[name] == "true" }
  end

  def self.reserve_dispatch(operation_id)
    CfdiIssueLifecycle.with_locked_records(operation_id) do |invoice, operation|
      next :not_pending unless CfdiEmailLifecycle.pending?(invoice, operation)
      next :recent if operation.events.where(kind: "email_dispatch_reserved")
                            .where("created_at > ?", RETRY_INTERVAL.ago).exists?

      invoice.events.create!(cfdi_invoice_operation: operation, kind: "email_dispatch_reserved")
      :reserved
    end
  end

  def self.enqueue_now(operation_id)
    return false unless enabled?
    return false unless reserve_dispatch(operation_id) == :reserved

    CfdiSendInvoiceEmailJob.perform_later(operation_id)
  rescue CfdiEmailLifecycle::Error
    false
  end

  def self.begin_preflight(operation_id)
    CfdiIssueLifecycle.with_locked_records(operation_id) do |invoice, operation|
      next [ :not_pending, nil ] unless CfdiEmailLifecycle.pending?(invoice, operation)

      attempts = operation.events.where(kind: "email_preflight_started")
      latest = attempts.order(created_at: :desc, id: :desc).first
      next [ :busy, nil ] if latest && latest.created_at > RETRY_INTERVAL.ago
      if attempts.count >= MAX_PREFLIGHT_ATTEMPTS
        exhaust!(invoice, operation)
        next [ :exhausted, nil ]
      end

      event = invoice.events.create!(cfdi_invoice_operation: operation, kind: "email_preflight_started")
      [ :started, event.id ]
    end
  end

  def self.record_preflight_failure(operation_id, attempt_id)
    CfdiIssueLifecycle.with_locked_records(operation_id) do |invoice, operation|
      next :not_pending unless CfdiEmailLifecycle.pending?(invoice, operation)

      attempts = operation.events.where(kind: "email_preflight_started")
      next :superseded unless attempts.order(created_at: :desc, id: :desc).first&.id == attempt_id

      invoice.events.create!(cfdi_invoice_operation: operation, kind: "email_preflight_failed")
      if attempts.count >= MAX_PREFLIGHT_ATTEMPTS
        exhaust!(invoice, operation)
        :exhausted
      else
        operation.update!(error_message: I18n.t("cfdi_invoices.email.preflight_failed"))
        :failed
      end
    end
  end

  def self.block_inconsistent(operation_id, requester_revoked: false)
    CfdiIssueLifecycle.with_locked_records(operation_id) do |invoice, operation|
      next unless operation.kind_email? && invoice.emailable? && operation.status_pending?
      next if operation.events.exists?(kind: "email_outbox_blocked")

      message = requester_revoked ? "cfdi_invoices.email.requester_revoked" : "cfdi_invoices.email.inconsistent_operation"
      operation.update!(error_message: I18n.t(message))
      invoice.events.create!(cfdi_invoice_operation: operation, kind: "email_outbox_blocked")
    end
  end

  def self.exhaust!(invoice, operation)
    operation.assign_attributes(error_message: I18n.t("cfdi_invoices.email.preflight_exhausted"), finished_at: Time.current)
    operation.fail_preflight!
    invoice.events.create!(cfdi_invoice_operation: operation, kind: "email_preflight_exhausted")
  end
  private_class_method :exhaust!
end
