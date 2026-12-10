class CfdiIssueLifecycle
  class Error < StandardError; end

  def self.claim(operation_id, request_event_id: nil)
    with_locked_records(operation_id) do |invoice, operation|
      raise Error, I18n.t("cfdi_invoices.issue.invalid_operation") unless operation.kind_issue?
      next :not_pending unless invoice.status_queued? && operation.status_pending?
      if request_event_id
        request = operation.events.find_by(id: request_event_id, kind: "issue_requested")
        requester = User.lock.find_by(id: request&.actor_id)
        raise Error, I18n.t("cfdi_invoices.issue.requester_revoked") unless requester&.admin?
      end

      invoice.claim!
      operation.update!(started_at: Time.current, error_message: nil)
      operation.claim!
      invoice.events.create!(cfdi_invoice_operation: operation, kind: "issue_started")
      :claimed
    end
  end

  def self.mark_uncertain(operation_id, response: nil)
    result = with_locked_records(operation_id) do |invoice, operation|
      raise Error, I18n.t("cfdi_invoices.issue.invalid_operation") unless operation.kind_issue?
      next :already_uncertain if invoice.status_uncertain? && operation.status_uncertain?
      unless invoice.status_processing? && operation.status_processing?
        raise Error, I18n.t("cfdi_invoices.issue.not_processing")
      end

      invoice.mark_uncertain!
      operation.mark_uncertain!
      attributes = { finished_at: Time.current }
      attributes[:response_snapshot] = provider_diagnostics(response) if response
      operation.update!(attributes)
      invoice.events.create!(cfdi_invoice_operation: operation, kind: "issue_uncertain")
      invoice.events.create!(cfdi_invoice_operation: operation, kind: "issue_verify_started")
      :uncertain
    end
    CfdiIssueVerifyJob.perform_later(operation_id, CfdiIssueVerifyJob::TIMEOUT.from_now.iso8601) if result == :uncertain
    result
  end

  def self.record_request(operation_id, issuer:, payload:)
    with_locked_records(operation_id) do |invoice, operation|
      raise Error, I18n.t("cfdi_invoices.issue.invalid_operation") unless operation.kind_issue?
      unless invoice.status_processing? && operation.status_processing?
        raise Error, I18n.t("cfdi_invoices.issue.not_processing")
      end

      invoice.update!(issuer_snapshot: issuer.slice("rfc", "legal_name", "tax_regime_code", "postal_code"))
      operation.update!(request_snapshot: payload)
    end
  end

  def self.reject_preflight(operation_id, message: I18n.t("cfdi_invoices.provider.invalid_payload"))
    with_locked_records(operation_id) do |invoice, operation|
      raise Error, I18n.t("cfdi_invoices.issue.invalid_operation") unless operation.kind_issue?
      unless invoice.status_processing? && operation.status_processing?
        raise Error, I18n.t("cfdi_invoices.issue.not_processing")
      end

      invoice.reject!
      operation.assign_attributes(error_message: message, finished_at: Time.current)
      operation.fail!
      invoice.events.create!(cfdi_invoice_operation: operation, kind: "issue_preflight_failed")
    end
  end

  def self.reject_issue(operation_id, response:, message: I18n.t("cfdi_invoices.issue.provider_rejected"))
    unless response.is_a?(Hash) && response["esValido"] == false && response["uuid"].blank?
      raise Error, I18n.t("cfdi_invoices.issue.invalid_rejection")
    end

    with_locked_records(operation_id) do |invoice, operation|
      raise Error, I18n.t("cfdi_invoices.issue.invalid_operation") unless operation.kind_issue?
      unless (invoice.status_processing? && operation.status_processing?) ||
             (invoice.status_uncertain? && operation.status_uncertain?)
        raise Error, I18n.t("cfdi_invoices.issue.not_processing")
      end

      uncertain = invoice.status_uncertain?
      uncertain ? invoice.reject_uncertain! : invoice.reject!
      operation.assign_attributes(
        error_message: message,
        response_snapshot: provider_diagnostics(response),
        finished_at: Time.current
      )
      uncertain ? operation.fail_uncertain! : operation.fail!
      invoice.events.create!(cfdi_invoice_operation: operation, kind: "issue_rejected")
      :rejected
    end
  end

  def self.confirm(operation_id, response:)
    uuid = response["uuid"] if response.is_a?(Hash)
    provider_id = response["idComprobante"] if response.is_a?(Hash)
    unless response.is_a?(Hash) && response["esValido"] == true &&
           uuid.is_a?(String) && CfdiInvoice::UUID_FORMAT.match?(uuid) &&
           provider_id.to_s.match?(/\A[1-9][0-9]{0,18}\z/)
      raise Error, I18n.t("cfdi_invoices.issue.invalid_confirmation")
    end
    uuid = uuid.downcase
    snapshot = { "esValido" => true, "uuid" => uuid, "idComprobante" => provider_id.to_s }
    substatus = response["subEstatusId"]
    snapshot["subEstatusId"] = substatus.to_s if substatus.to_s.match?(/\A[0-9]{1,6}\z/)
    folio = response["folio"]
    snapshot["folio"] = folio.to_s if folio.to_s.match?(/\A[0-9]{1,18}\z/)

    result, document_operation_id = with_locked_records(operation_id) do |invoice, operation|
      raise Error, I18n.t("cfdi_invoices.issue.invalid_operation") unless operation.kind_issue?
      if invoice.status_issued? && operation.status_succeeded? && invoice.uuid == uuid && invoice.provider_id == provider_id.to_s
        next [ :already_confirmed, nil ]
      end
      unless (invoice.status_processing? && operation.status_processing?) ||
             (invoice.status_uncertain? && operation.status_uncertain?)
        raise Error, I18n.t("cfdi_invoices.issue.not_processing")
      end

      uncertain = invoice.status_uncertain?
      invoice.assign_attributes(uuid: uuid, provider_id: provider_id.to_s)
      invoice.provider_confirmation_verified = true
      invoice.confirm_issue!
      operation.assign_attributes(response_snapshot: snapshot, finished_at: Time.current)
      uncertain ? operation.confirm_uncertain! : operation.succeed!
      invoice.operations.create!(kind: :email, attempt: 1, operation_key: SecureRandom.uuid)
      documents = invoice.operations.create!(kind: :sync_documents, attempt: 1, operation_key: SecureRandom.uuid)
      invoice.events.create!(cfdi_invoice_operation: documents, kind: "documents_sync_requested")
      invoice.events.create!(cfdi_invoice_operation: operation, kind: "issue_succeeded")
      [ :confirmed, documents.id ]
    end
    CfdiDocumentsOutbox.enqueue_now(document_operation_id) if document_operation_id
    result
  end

  PROVIDER_DIAGNOSTIC_KEYS = %w[esValido uuid idComprobante subEstatusId descripcion errores httpStatus body].freeze

  def self.provider_diagnostics(response)
    response.to_h.slice(*PROVIDER_DIAGNOSTIC_KEYS).transform_values do |value|
      case value
      when String then value.truncate(4000)
      when Hash, Array then value.to_json.truncate(4000)
      else value
      end
    end
  end

  def self.with_locked_records(operation_id)
    CfdiInvoice.transaction do
      operation = CfdiInvoiceOperation.find(operation_id)
      invoice = CfdiInvoice.lock.find(operation.cfdi_invoice_id)
      operation.lock!
      raise Error, I18n.t("cfdi_invoices.issue.invoice_changed") if operation.cfdi_invoice_id != invoice.id

      yield invoice, operation
    end
  end
end
