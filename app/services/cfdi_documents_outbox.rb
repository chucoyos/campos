class CfdiDocumentsOutbox
  MAX_ATTEMPTS = 3
  RETRY_INTERVAL = 2.minutes
  LEASE_DURATION = 10.minutes

  def self.enabled?
    ENV["FACTURADOR_DOCUMENT_SYNC_ENABLED"] == "true"
  end

  def self.enqueue_now(operation_id)
    return false unless enabled?
    return false unless reserve_dispatch(operation_id) == :reserved

    raise ActiveJob::EnqueueError, "No se pudo encolar la sincronización de documentos" unless CfdiSyncDocumentsJob.perform_later(operation_id)
    true
  rescue StandardError => error
    Rails.logger.error("No se pudo encolar la sincronización CFDI #{operation_id}: #{error.class}")
    false
  end

  def self.reserve_dispatch(operation_id)
    CfdiIssueLifecycle.with_locked_records(operation_id) do |invoice, operation|
      next :not_pending unless eligible?(invoice, operation)
      next :recent if operation.events.where(kind: "documents_dispatch_reserved")
                            .where("created_at > ?", RETRY_INTERVAL.ago).exists?

      invoice.events.create!(cfdi_invoice_operation: operation, kind: "documents_dispatch_reserved")
      :reserved
    end
  end

  def self.begin_attempt(operation_id)
    CfdiIssueLifecycle.with_locked_records(operation_id) do |invoice, operation|
      next [ :not_pending, nil ] unless eligible?(invoice, operation)

      last_attempt = operation.events.where(kind: "documents_sync_started").order(:id).last
      if last_attempt
        last_failure = operation.events.where(kind: "documents_sync_failed").where("id > ?", last_attempt.id).order(:id).last
        next [ :busy, nil ] if last_failure ? last_failure.created_at > RETRY_INTERVAL.ago : last_attempt.created_at > LEASE_DURATION.ago
      end
      if operation.events.where(kind: "documents_sync_started").count >= MAX_ATTEMPTS
        operation.assign_attributes(error_message: I18n.t("cfdi_invoices.documents.auto_exhausted"), finished_at: Time.current)
        operation.fail_preflight!
        invoice.events.create!(cfdi_invoice_operation: operation, kind: "documents_sync_exhausted")
        next [ :exhausted, nil ]
      end

      event = invoice.events.create!(cfdi_invoice_operation: operation, kind: "documents_sync_started")
      [ :started, event.id ]
    end
  end

  def self.finish(operation_id, attempt_id, error: false)
    CfdiIssueLifecycle.with_locked_records(operation_id) do |invoice, operation|
      next :not_pending unless operation.kind_sync_documents? && operation.status_pending?
      attempt = operation.events.where(kind: "documents_sync_started").order(:id).last
      next :superseded unless attempt&.id == attempt_id

      if error
        operation.update!(error_message: I18n.t("cfdi_invoices.documents.auto_failed"))
        invoice.events.create!(cfdi_invoice_operation: operation, kind: "documents_sync_failed")
        :failed
      else
        operation.assign_attributes(error_message: nil, started_at: attempt.created_at, finished_at: Time.current)
        operation.claim!
        operation.succeed!
        invoice.events.create!(cfdi_invoice_operation: operation, kind: "documents_sync_succeeded")
        :synced
      end
    end
  end

  def self.eligible?(invoice, operation)
    operation.kind_sync_documents? && operation.status_pending? && invoice.status_issued? &&
      operation.events.exists?(kind: "documents_sync_requested")
  end
  private_class_method :eligible?
end
