class CfdiCancelLifecycle
  class Error < StandardError; end

  def self.claim(operation_id, request_event_id: nil)
    CfdiIssueLifecycle.with_locked_records(operation_id) do |invoice, operation|
      validate_operation!(operation)
      next :not_pending unless invoice.status_cancel_pending? && operation.status_pending?
      if request_event_id
        request = operation.events.find_by(id: request_event_id, kind: "cancel_requested")
        requester = User.lock.find_by(id: request&.actor_id)
        raise Error, I18n.t("cfdi_invoices.cancellation.requester_revoked") unless requester&.admin?
      end

      operation.update!(started_at: Time.current, error_message: nil)
      operation.claim!
      invoice.events.create!(cfdi_invoice_operation: operation, kind: "cancel_started")
      :claimed
    end
  end

  def self.confirm(operation_id, response:, confirmed_at: Time.current, trigger: "auto_cancel")
    diagnostics = provider_diagnostics(response)
    uuid = diagnostics["uuid"].to_s.presence

    email_operation = CfdiIssueLifecycle.with_locked_records(operation_id) do |invoice, operation|
      validate_operation!(operation)
      validate_active!(invoice, operation)
      unless uuid&.match?(CfdiInvoice::UUID_FORMAT) && uuid.casecmp?(invoice.uuid)
        raise Error, I18n.t("cfdi_invoices.cancellation.uuid_mismatch")
      end
      unless cancelled_response?(response)
        raise Error, I18n.t("cfdi_invoices.cancellation.invalid_confirmation")
      end

      invoice.assign_attributes(
        cancelled_at: confirmed_at,
        remote_status: diagnostics["descripcion"].presence || "Cancelado",
        remote_status_code: diagnostics["subEstatusId"].presence,
        remote_status_checked_at: Time.current
      )
      invoice.confirm_cancellation!
      operation.assign_attributes(response_snapshot: diagnostics, finished_at: Time.current)
      operation.error_message = nil
      operation.status_processing? ? operation.succeed! : operation.confirm_uncertain!
      invoice.events.create!(cfdi_invoice_operation: operation, kind: "cancel_succeeded",
                             details: { "confirmed_at" => confirmed_at.iso8601 })
      request_actor_id = operation.events.find_by(kind: "cancel_requested")&.actor_id
      create_cancel_email_operation(invoice, actor_id: request_actor_id, trigger: trigger)
    end

    CfdiEmailOutbox.enqueue_now(email_operation.id) if email_operation
    :cancelled
  end

  def self.mark_pending(operation_id, response:)
    result = CfdiIssueLifecycle.with_locked_records(operation_id) do |invoice, operation|
      validate_operation!(operation)
      validate_active!(invoice, operation)
      unless pending_response?(response)
        raise Error, I18n.t("cfdi_invoices.cancellation.invalid_response")
      end

      diagnostics = provider_diagnostics(response)
      uuid = diagnostics["uuid"].to_s
      unless uuid.match?(CfdiInvoice::UUID_FORMAT) && uuid.casecmp?(invoice.uuid)
        raise Error, I18n.t("cfdi_invoices.cancellation.uuid_mismatch")
      end
      operation.update!(
        response_snapshot: diagnostics,
        error_message: I18n.t("cfdi_invoices.cancellation.pending")
      )
      invoice.update!(
        remote_status: diagnostics["descripcion"].presence || "Emitido (Espera Cancelación)",
        remote_status_code: diagnostics["subEstatusId"].presence,
        remote_status_checked_at: Time.current
      )
      operation.mark_uncertain! if operation.status_processing?
      invoice.events.create!(cfdi_invoice_operation: operation, kind: "cancel_pending")
      :pending
    end
    broadcast_progress(operation_id)
    result
  end

  def self.reject(operation_id, response: nil, message: I18n.t("cfdi_invoices.cancellation.provider_rejected"))
    diagnostics = provider_diagnostics(response)
    CfdiIssueLifecycle.with_locked_records(operation_id) do |invoice, operation|
      validate_operation!(operation)
      unless invoice.status_cancel_pending? &&
             (operation.status_processing? || operation.status_uncertain?)
        raise Error, I18n.t("cfdi_invoices.cancellation.invalid_operation")
      end

      invoice.reject_cancellation!
      invoice.assign_attributes(
        remote_status: diagnostics["descripcion"].presence || "Emitido",
        remote_status_code: diagnostics["subEstatusId"].presence,
        remote_status_checked_at: Time.current
      )
      invoice.save!
      operation.assign_attributes(error_message: message, finished_at: Time.current)
      operation.assign_attributes(response_snapshot: diagnostics) if diagnostics.present?
      operation.status_processing? ? operation.fail! : operation.fail_uncertain!
      invoice.events.create!(cfdi_invoice_operation: operation, kind: "cancel_rejected")
      :rejected
    end
  end

  def self.mark_uncertain(operation_id, error: nil)
    result = CfdiIssueLifecycle.with_locked_records(operation_id) do |invoice, operation|
      validate_operation!(operation)
      validate_processing!(invoice, operation)
      operation.assign_attributes(
        error_message: I18n.t("cfdi_invoices.cancellation.uncertain"),
        finished_at: Time.current
      )
      if error.respond_to?(:status)
        operation.response_snapshot = provider_diagnostics(
          { "httpStatus" => error.status, "body" => error.body }
        )
      end
      operation.mark_uncertain!
      invoice.events.create!(cfdi_invoice_operation: operation, kind: "cancel_uncertain")
      :uncertain
    end
    broadcast_progress(operation_id)
    result
  end

  def self.cancelled_response?(response)
    return false unless response.is_a?(Hash)

    response["subEstatusId"].to_i == 3 || provider_error_codes(response).include?("FAC106") ||
      response["descripcion"].to_s.downcase.match?(/\bcancelad[oa]\b/)
  end

  def self.pending_response?(response)
    return false unless response.is_a?(Hash)

    (response["esValido"] == true && response["subEstatusId"].to_i == 4) ||
      provider_error_codes(response).include?("FAC092") ||
      response["descripcion"].to_s.downcase.match?(/espera cancel|proceso de cancel/)
  end

  def self.provider_error_codes(response)
    errors = response["errores"]
    errors = JSON.parse(errors) if errors.is_a?(String)
    Array(errors).filter_map { |error| error["codigo"].to_s.presence if error.is_a?(Hash) }
  rescue JSON::ParserError
    []
  end
  private_class_method :provider_error_codes

  def self.broadcast_progress(operation_id)
    operation = CfdiInvoiceOperation.find(operation_id)
    request = operation.events.find_by(kind: "cancel_requested")
    return unless request&.actor_id

    Turbo::StreamsChannel.broadcast_replace_to(
      [ "cfdi_cancel", request.actor_id ],
      target: "cfdi_cancel_progress",
      partial: "cfdi_invoices/cancel_progress",
      locals: { invoices: CfdiInvoice.cancelling_for(request.actor_id).order(:id) }
    )
  rescue StandardError, LoadError => error
    Rails.logger.error(
      "[CfdiCancelLifecycle] broadcast de cancelación falló: #{error.class}: #{error.message}"
    )
  end
  private_class_method :broadcast_progress

  def self.provider_diagnostics(response)
    return {} unless response.is_a?(Hash)

    response.slice(*CfdiIssueLifecycle::PROVIDER_DIAGNOSTIC_KEYS).transform_values do |value|
      case value
      when String then value.truncate(4000)
      when Hash, Array then value.to_json.truncate(4000)
      else value
      end
    end
  end

  def self.create_cancel_email_operation(invoice, actor_id:, trigger:)
    return if invoice.operations.where(kind: :email).where(
      "EXISTS (SELECT 1 FROM cfdi_invoice_events WHERE cfdi_invoice_events.cfdi_invoice_operation_id = cfdi_invoice_operations.id AND cfdi_invoice_events.kind = ?)",
      "email_cancel_requested"
    ).exists?

    operation = invoice.operations.create!(
      kind: :email,
      attempt: invoice.operations.where(kind: :email).maximum(:attempt).to_i + 1,
      operation_key: SecureRandom.uuid
    )
    invoice.events.create!(cfdi_invoice_operation: operation, actor_id: actor_id, kind: "email_cancel_requested",
                           details: { "trigger" => trigger })
    operation
  end
  private_class_method :create_cancel_email_operation

  def self.validate_operation!(operation)
    raise Error, I18n.t("cfdi_invoices.cancellation.invalid_operation") unless operation.kind_cancel?
  end
  private_class_method :validate_operation!

  def self.validate_processing!(invoice, operation)
    unless invoice.status_cancel_pending? && operation.status_processing?
      raise Error, I18n.t("cfdi_invoices.cancellation.invalid_operation")
    end
  end
  private_class_method :validate_processing!

  def self.validate_active!(invoice, operation)
    unless invoice.status_cancel_pending? && (operation.status_processing? || operation.status_uncertain?)
      raise Error, I18n.t("cfdi_invoices.cancellation.invalid_operation")
    end
  end
  private_class_method :validate_active!
end
