class CfdiIssueOutbox
  class Error < StandardError; end

  MAX_PREFLIGHT_ATTEMPTS = 3
  RETRY_INTERVAL = 2.minutes
  ISSUER_ENV = {
    "rfc" => "FACTURADOR_ISSUER_RFC",
    "legal_name" => "FACTURADOR_ISSUER_NAME",
    "tax_regime_code" => "FACTURADOR_ISSUER_TAX_REGIME",
    "postal_code" => "FACTURADOR_ISSUER_POSTAL_CODE"
  }.freeze

  def self.enabled?
    %w[FACTURADOR_OUTBOX_ENABLED FACTURADOR_ISSUE_ENABLED].all? { |name| ENV[name] == "true" }
  end

  def self.configured_issuer
    ISSUER_ENV.transform_values { |name| ENV[name].to_s.strip }
  end

  def self.request(operation_id:, actor:, lock_version:, issuer:)
    raise Error, I18n.t("cfdi_invoices.provider.issue_disabled") unless enabled?

    CfdiIssueLifecycle.with_locked_records(operation_id) do |invoice, operation|
      requester = User.lock.find_by(id: actor&.id)
      raise Error, I18n.t("cfdi_invoices.preparation.unauthorized") unless requester&.admin?
      validate_issue!(operation)
      raise Error, I18n.t("cfdi_invoices.issue.not_pending") unless invoice.status_queued? && operation.status_pending?
      validate_pristine!(invoice, operation)
      next :already_requested if operation.events.exists?(kind: "issue_requested")

      unless invoice.operations.where(kind: :issue, status: :pending).count == 1
        raise Error, I18n.t("cfdi_invoices.issue.inconsistent_pending")
      end
      unless lock_version.to_s.match?(/\A[0-9]+\z/) && invoice.lock_version.to_s == lock_version.to_s
        raise Error, I18n.t("cfdi_invoices.preparation.stale")
      end
      current_issuer = validate_issuer!(issuer)
      invoice.update!(issuer_snapshot: current_issuer)
      invoice.events.create!(cfdi_invoice_operation: operation, actor: requester, kind: "issue_requested")
      :requested
    end
  end

  def self.retry_rejected(invoice_id:, actor:, lock_version:, issuer:)
    raise Error, I18n.t("cfdi_invoices.provider.issue_disabled") unless enabled?

    last_id = CfdiInvoiceOperation.where(cfdi_invoice_id: invoice_id, kind: :issue).order(:attempt).last&.id
    raise Error, I18n.t("cfdi_invoices.issue.not_rejected") unless last_id

    CfdiIssueLifecycle.with_locked_records(last_id) do |invoice, operation|
      requester = User.lock.find_by(id: actor&.id)
      raise Error, I18n.t("cfdi_invoices.preparation.unauthorized") unless requester&.admin?
      validate_issue!(operation)
      raise Error, I18n.t("cfdi_invoices.issue.not_rejected") unless invoice.status_rejected? && operation.status_failed?
      provider_rejected = operation.response_snapshot.to_h["esValido"] == false && operation.response_snapshot.to_h["uuid"].blank?
      preflight_failed = operation.events.exists?(kind: "issue_preflight_failed")
      unless provider_rejected || preflight_failed
        raise Error, I18n.t("cfdi_invoices.issue.retry_not_failed")
      end
      unless lock_version.to_s.match?(/\A[0-9]+\z/) && invoice.lock_version.to_s == lock_version.to_s
        raise Error, I18n.t("cfdi_invoices.issue.retry_stale")
      end
      validate_issuer!(issuer)

      invoice.retry_rejected!
      retry_operation = invoice.operations.create!(kind: :issue, attempt: operation.attempt + 1, operation_key: SecureRandom.uuid)
      invoice.events.create!(cfdi_invoice_operation: retry_operation, actor: requester, kind: "issue_retry_requested")
      request(operation_id: retry_operation.id, actor: requester, lock_version: invoice.lock_version, issuer: issuer)
    end
  end

  def self.reserve_dispatch(operation_id)
    CfdiIssueLifecycle.with_locked_records(operation_id) do |invoice, operation|
      validate_issue!(operation)
      next :not_pending unless invoice.status_queued? && operation.status_pending?
      next :blocked if operation.events.exists?(kind: "issue_outbox_blocked")
      validate_pristine!(invoice, operation)
      next :not_requested unless operation.events.exists?(kind: "issue_requested")
      next :recent if operation.events.where(kind: "issue_dispatch_reserved")
                            .where("created_at > ?", RETRY_INTERVAL.ago).exists?

      invoice.events.create!(cfdi_invoice_operation: operation, kind: "issue_dispatch_reserved")
      :reserved
    end
  end

  def self.enqueue_now(operation_id)
    return false unless enabled?
    return false unless reserve_dispatch(operation_id) == :reserved

    CfdiIssueInvoiceJob.perform_later(operation_id)
  rescue Error
    false
  end

  def self.begin_preflight(operation_id)
    CfdiIssueLifecycle.with_locked_records(operation_id) do |invoice, operation|
      validate_issue!(operation)
      next [ :not_pending, nil, nil ] unless invoice.status_queued? && operation.status_pending?
      next [ :blocked, nil, nil ] if operation.events.exists?(kind: "issue_outbox_blocked")
      validate_pristine!(invoice, operation)
      request_event = operation.events.find_by(kind: "issue_requested")
      next [ :not_requested, nil, nil ] unless request_event
      requester = User.lock.find_by(id: request_event.actor_id)
      unless requester&.admin?
        fail_pending!(invoice, operation, message: I18n.t("cfdi_invoices.issue.requester_revoked"),
                      event: "issue_request_revoked")
        next [ :revoked, nil, nil ]
      end

      attempts = operation.events.where(kind: "issue_preflight_started")
      latest = attempts.order(created_at: :desc, id: :desc).first
      next [ :busy, nil, nil ] if latest && latest.created_at > RETRY_INTERVAL.ago
      if attempts.count >= MAX_PREFLIGHT_ATTEMPTS
        exhaust!(invoice, operation)
        next [ :exhausted, nil, nil ]
      end

      event = invoice.events.create!(cfdi_invoice_operation: operation, kind: "issue_preflight_started")
      [ :started, event.id, request_event.id ]
    end
  end

  def self.record_preflight_failure(operation_id, attempt_id)
    CfdiIssueLifecycle.with_locked_records(operation_id) do |invoice, operation|
      validate_issue!(operation)
      next :not_pending unless invoice.status_queued? && operation.status_pending?

      attempts = operation.events.where(kind: "issue_preflight_started")
      next :superseded unless attempts.order(created_at: :desc, id: :desc).first&.id == attempt_id

      invoice.events.create!(cfdi_invoice_operation: operation, kind: "issue_preflight_failed")
      if attempts.count >= MAX_PREFLIGHT_ATTEMPTS
        exhaust!(invoice, operation)
        :exhausted
      else
        operation.update!(error_message: I18n.t("cfdi_invoices.issue.preflight_failed"))
        :failed
      end
    end
  end

  def self.block_inconsistent(operation_id)
    CfdiIssueLifecycle.with_locked_records(operation_id) do |invoice, operation|
      next unless operation.kind_issue? && invoice.status_queued? && operation.status_pending?
      next if operation.events.exists?(kind: "issue_outbox_blocked")

      operation.update!(error_message: I18n.t("cfdi_invoices.issue.inconsistent_pending"))
      invoice.events.create!(cfdi_invoice_operation: operation, kind: "issue_outbox_blocked")
    end
  end

  def self.validate_issue!(operation)
    raise Error, I18n.t("cfdi_invoices.issue.invalid_operation") unless operation.kind_issue?
  end
  private_class_method :validate_issue!

  def self.validate_issuer!(issuer)
    current_issuer = configured_issuer
    raise Error, I18n.t("cfdi_invoices.provider.missing_issuer") if current_issuer.values.any?(&:blank?)
    raise Error, I18n.t("cfdi_invoices.issue.issuer_changed") unless issuer == current_issuer

    current_issuer
  end
  private_class_method :validate_issuer!

  def self.validate_pristine!(invoice, operation)
    return if invoice.uuid.blank? && invoice.provider_id.blank? && operation.started_at.nil? &&
              operation.finished_at.nil? && operation.request_snapshot.nil? && operation.response_snapshot.nil?

    raise Error, I18n.t("cfdi_invoices.issue.inconsistent_pending")
  end
  private_class_method :validate_pristine!

  def self.exhaust!(invoice, operation)
    fail_pending!(invoice, operation, message: I18n.t("cfdi_invoices.issue.preflight_exhausted"),
                  event: "issue_preflight_exhausted")
  end
  private_class_method :exhaust!

  def self.fail_pending!(invoice, operation, message:, event:)
    invoice.reject_pending!
    operation.assign_attributes(error_message: message, finished_at: Time.current)
    operation.fail_preflight!
    invoice.events.create!(cfdi_invoice_operation: operation, kind: event)
  end
  private_class_method :fail_pending!
end
