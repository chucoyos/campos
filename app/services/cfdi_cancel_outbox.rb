class CfdiCancelOutbox
  class Error < StandardError; end

  MAX_PREFLIGHT_ATTEMPTS = 3
  RETRY_INTERVAL = 2.minutes

  def self.enabled?
    %w[FACTURADOR_CANCEL_OUTBOX_ENABLED FACTURADOR_CANCEL_ENABLED].all? { |name| ENV[name] == "true" }
  end

  def self.request(invoice_id:, actor:, lock_version:, motive:, replacement_uuid: nil)
    raise Error, I18n.t("cfdi_invoices.cancellation.disabled") unless enabled?

    CfdiInvoice.transaction do
      invoice = CfdiInvoice.lock.find(invoice_id)
      requester = User.lock.find_by(id: actor&.id)
      raise Error, I18n.t("cfdi_invoices.preparation.unauthorized") unless requester&.admin?
      raise Error, I18n.t("cfdi_invoices.cancellation.stale") unless lock_version.to_s == invoice.lock_version.to_s
      raise Error, I18n.t("cfdi_invoices.cancellation.not_cancellable") unless invoice.status_issued? &&
                                                                                    invoice.uuid.present?
      active = invoice.operations.where(kind: :cancel, status: %i[pending processing uncertain])
      raise Error, I18n.t("cfdi_invoices.cancellation.already_requested") if active.exists?

      motive = motive.to_s
      replacement = replacement_uuid.to_s.strip.downcase.presence
      validate_motive!(motive, replacement)

      attempt = invoice.operations.where(kind: :cancel).maximum(:attempt).to_i + 1
      operation = invoice.operations.create!(
        kind: :cancel, attempt: attempt, operation_key: SecureRandom.uuid,
        request_snapshot: { "motivo" => motive, "folioSustitucion" => replacement }.compact
      )
      invoice.update!(cancellation_motive: motive, replacement_uuid: replacement)
      invoice.events.create!(
        cfdi_invoice_operation: operation,
        actor: requester,
        kind: "cancel_requested",
        details: { "motive" => motive, "replacement_uuid" => replacement }.compact
      )
      invoice.request_cancellation!
      operation
    end
  end

  def self.enqueue_now(operation_id)
    return false unless enabled?
    return false unless reserve_dispatch(operation_id) == :reserved

    CfdiCancelInvoiceJob.perform_later(operation_id)
  rescue Error, CfdiCancelLifecycle::Error
    false
  end

  def self.reserve_dispatch(operation_id)
    CfdiIssueLifecycle.with_locked_records(operation_id) do |invoice, operation|
      validate_operation!(operation)
      next :not_pending unless pending?(invoice, operation)
      next :recent if operation.events.where(kind: "cancel_dispatch_reserved")
                            .where("created_at > ?", RETRY_INTERVAL.ago).exists?

      invoice.events.create!(cfdi_invoice_operation: operation, kind: "cancel_dispatch_reserved")
      :reserved
    end
  end

  def self.begin_preflight(operation_id)
    CfdiIssueLifecycle.with_locked_records(operation_id) do |invoice, operation|
      validate_operation!(operation)
      next [ :not_pending, nil, nil ] unless pending?(invoice, operation)
      request_event = operation.events.find_by(kind: "cancel_requested")
      next [ :not_requested, nil, nil ] unless request_event
      requester = User.lock.find_by(id: request_event.actor_id)
      unless requester&.admin?
        reject_pending!(invoice, operation, event: "cancel_request_revoked",
                         message: I18n.t("cfdi_invoices.cancellation.requester_revoked"))
        next [ :revoked, nil, nil ]
      end

      attempts = operation.events.where(kind: "cancel_preflight_started")
      latest = attempts.order(created_at: :desc, id: :desc).first
      next [ :busy, nil, nil ] if latest && latest.created_at > RETRY_INTERVAL.ago
      if attempts.count >= MAX_PREFLIGHT_ATTEMPTS
        reject_pending!(invoice, operation, event: "cancel_preflight_exhausted",
                        message: I18n.t("cfdi_invoices.cancellation.preflight_exhausted"))
        next [ :exhausted, nil, nil ]
      end

      event = invoice.events.create!(cfdi_invoice_operation: operation, kind: "cancel_preflight_started")
      [ :started, event.id, request_event.id ]
    end
  end

  def self.record_preflight_failure(operation_id, attempt_id)
    CfdiIssueLifecycle.with_locked_records(operation_id) do |invoice, operation|
      validate_operation!(operation)
      next :not_pending unless pending?(invoice, operation)

      attempts = operation.events.where(kind: "cancel_preflight_started")
      next :superseded unless attempts.order(created_at: :desc, id: :desc).first&.id == attempt_id

      invoice.events.create!(cfdi_invoice_operation: operation, kind: "cancel_preflight_failed")
      if attempts.count >= MAX_PREFLIGHT_ATTEMPTS
        reject_pending!(invoice, operation, event: "cancel_preflight_exhausted",
                        message: I18n.t("cfdi_invoices.cancellation.preflight_exhausted"))
        :exhausted
      else
        operation.update!(error_message: I18n.t("cfdi_invoices.cancellation.preflight_failed"))
        :failed
      end
    end
  end

  def self.block_inconsistent(operation_id)
    CfdiIssueLifecycle.with_locked_records(operation_id) do |invoice, operation|
      next unless operation.kind_cancel? && invoice.status_cancel_pending? && operation.status_pending?
      next if operation.events.exists?(kind: "cancel_outbox_blocked")

      reject_pending!(
        invoice,
        operation,
        event: "cancel_outbox_blocked",
        message: I18n.t("cfdi_invoices.cancellation.inconsistent_operation")
      )
    end
  end

  def self.pending?(invoice, operation)
    operation.kind_cancel? && invoice.status_cancel_pending? && operation.status_pending? &&
      !operation.events.exists?(kind: "cancel_outbox_blocked")
  end

  def self.validate_motive!(motive, replacement_uuid)
    unless CfdiInvoice::CANCELLATION_MOTIVES.include?(motive)
      raise Error, I18n.t("cfdi_invoices.cancellation.invalid_motive")
    end
    if motive == "01" && !replacement_uuid.to_s.match?(CfdiInvoice::UUID_FORMAT)
      raise Error, I18n.t("cfdi_invoices.cancellation.replacement_required")
    end
    if motive != "01" && replacement_uuid.present?
      raise Error, I18n.t("cfdi_invoices.cancellation.replacement_not_allowed")
    end
  end
  private_class_method :validate_motive!

  def self.validate_operation!(operation)
    raise Error, I18n.t("cfdi_invoices.cancellation.invalid_operation") unless operation.kind_cancel?
  end
  private_class_method :validate_operation!

  def self.reject_pending!(invoice, operation, event:, message:)
    invoice.reject_cancellation!
    operation.assign_attributes(error_message: message, finished_at: Time.current)
    operation.fail_preflight!
    invoice.events.create!(cfdi_invoice_operation: operation, kind: event)
  end
  private_class_method :reject_pending!
end
