module CfdiInvoicesHelper
  def cfdi_money(amount)
    number_to_currency(amount, unit: "$", separator: ".", delimiter: ",", format: "%u%n")
  end

  def cfdi_tax_label(tax_object)
    t("cfdi_invoices.ui.tax_objects.#{tax_object}", default: tax_object.to_s)
  end

  def cfdi_mail_state(invoice)
    invoice.operations.select(&:kind_email?).max_by(&:attempt)&.status || "pending"
  end

  def cfdi_latest_operation(invoice, kind)
    predicate = :"kind_#{kind}?"
    invoice.operations.select do |operation|
      if operation.respond_to?(predicate)
        operation.public_send(predicate)
      else
        operation.respond_to?(:kind) && operation.kind.to_s == kind.to_s
      end
    end.max_by(&:attempt)
  end

  # Solo muestra errores de operaciones que siguen vigentes: la emisión si la factura no está emitida y el correo si falló.
  def cfdi_current_errors(invoice)
    issue = cfdi_latest_operation(invoice, :issue)
    email = cfdi_latest_operation(invoice, :email)
    cancellation = cfdi_latest_operation(invoice, :cancel)
    errors = []
    errors.concat(Array(cfdi_operation_error(issue))) if !invoice.status_issued? && issue && (issue.status_failed? || issue.status_uncertain?)
    errors.concat(Array(cfdi_operation_error(cancellation))) if cancellation &&
      (cancellation.status_failed? || (cancellation.status_uncertain? && !invoice.status_cancel_pending?))
    errors.concat(Array(cfdi_operation_error(email))) if email && (email.status_failed? || email.status_uncertain?)
    errors.uniq
  end

  def cfdi_serie(invoice)
    snapshot = cfdi_latest_operation(invoice, :issue)&.request_snapshot
    snapshot["serie"].presence if snapshot.is_a?(Hash)
  end

  def cfdi_folio(invoice)
    snapshot = invoice.operations.select { |operation| operation.kind_issue? && operation.status_succeeded? }
                      .max_by(&:attempt)&.response_snapshot
    snapshot["folio"].presence if snapshot.is_a?(Hash)
  end

  # Mismo criterio que el encabezado de referencia: serie y folio, con respaldo progresivo hasta el id interno.
  def cfdi_heading(invoice)
    serie = cfdi_serie(invoice)
    folio = cfdi_folio(invoice)
    return "#{serie} #{folio}" if serie && folio
    folio || serie || "##{invoice.id}"
  end

  def cfdi_mail_icon(invoice)
    case cfdi_mail_state(invoice)
    when "succeeded" then "mark_email_read"
    when "failed" then "mail_off"
    when "processing" then "outgoing_mail"
    else "mail"
    end
  end

  def cfdi_status_appearance(invoice)
    case invoice.status
    when "issued" then { classes: "bg-emerald-100 text-emerald-900", icon: "verified" }
    when "cancelled" then { classes: "bg-slate-200 text-slate-900", icon: "block" }
    when "cancel_pending" then { classes: "bg-amber-100 text-amber-900", icon: "pending" }
    when "rejected" then { classes: "bg-red-100 text-red-900", icon: "error" }
    when "uncertain" then { classes: "bg-amber-100 text-amber-900", icon: "help" }
    when "processing" then { classes: "bg-sky-100 text-sky-900", icon: "hourglass_top" }
    else { classes: "bg-slate-200 text-slate-800", icon: "edit_note" }
    end
  end

  def cfdi_safe_snapshot(value, allowed)
    case value
    when Hash
      value.each_with_object({}) do |(key, item), result|
        result[key] = cfdi_safe_snapshot(item, allowed) if allowed.include?(key.to_s)
      end
    when Array
      value.map { |item| cfdi_safe_snapshot(item, allowed) }
    when String, Numeric, TrueClass, FalseClass, NilClass
      value
    end
  end

  def cfdi_request_snapshot(operation)
    allowed = %w[emisor receptor conceptos version fecha formaPago subTotal moneda total tipoDeComprobante exportacion
                 metodoPago lugarExpedicion impuestos totalImpuestosTrasladados traslados rfc nombre regimenFiscal sucursal
                 codigoPostal pais usoCFDI regimenFiscalReceptor domicilioFiscalReceptor direccionIDFacturador direccion
                 claveProdServ cantidad claveUnidad descripcion valorUnitario importe objetoImp base impuesto tipoFactor tasaOCuota
                 serie descripcionFacturador]
    cfdi_safe_snapshot(operation.request_snapshot, allowed)
  end

  def cfdi_response_snapshot(operation)
    cfdi_safe_snapshot(operation.response_snapshot, %w[esValido uuid idComprobante subEstatusId descripcion errores httpStatus body])
  end

  def cfdi_operation_error(operation)
    return if operation.error_message.blank?

    if operation.error_message == t("cfdi_invoices.issue.provider_rejected")
      provider_errors = cfdi_provider_errors(operation)
      return provider_errors if provider_errors.any?
    end

    allowed = %w[cfdi_invoices.provider.invalid_payload cfdi_invoices.provider.issue_disabled
                 cfdi_invoices.issue.preflight_failed cfdi_invoices.issue.preflight_exhausted
                 cfdi_invoices.issue.provider_rejected
                 cfdi_invoices.issue.requester_revoked cfdi_invoices.issue.inconsistent_pending
                 cfdi_invoices.email.invalid_recipient cfdi_invoices.email.disabled cfdi_invoices.email.uncertain
                 cfdi_invoices.email.inconsistent_operation cfdi_invoices.email.preflight_failed
                 cfdi_invoices.email.preflight_exhausted cfdi_invoices.email.requester_revoked
                 cfdi_invoices.cancellation.disabled cfdi_invoices.cancellation.pending
                 cfdi_invoices.cancellation.provider_rejected cfdi_invoices.cancellation.uncertain
                 cfdi_invoices.cancellation.preflight_failed cfdi_invoices.cancellation.preflight_exhausted
                 cfdi_invoices.cancellation.requester_revoked cfdi_invoices.cancellation.inconsistent_operation]
    allowed.map { |key| t(key) }.find { |message| message == operation.error_message } ||
      t("cfdi_invoices.ui.error_generic")
  end

  # Facturador devuelve `errores` como JSON serializado dentro del JSON de respuesta.
  def cfdi_provider_errors(operation)
    snapshot = operation.response_snapshot
    raw = snapshot.is_a?(Hash) ? snapshot["errores"] : nil
    list = raw.is_a?(String) ? parse_provider_errors(raw) : raw
    Array(list).filter_map do |error|
      next unless error.is_a?(Hash)

      code, message = error.values_at("codigo", "mensaje").map { |value| value.to_s.strip }
      [ code, message ].reject(&:blank?).join(": ").presence
    end
  end

  def parse_provider_errors(raw)
    JSON.parse(raw)
  rescue JSON::ParserError
    []
  end
end
