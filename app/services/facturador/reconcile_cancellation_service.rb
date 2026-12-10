module Facturador
  class ReconcileCancellationService
    SEARCH_DAYS_BEFORE = 7
    SEARCH_DAYS_AFTER = 1
    SEARCH_TAKE = 100

    class Error < StandardError; end

    def self.call(invoice_id:, client:)
      invoice = CfdiInvoice.find(invoice_id)
      operation = invoice.operations.where(kind: :cancel).order(:attempt).last
      unless invoice.status_cancel_pending? && operation &&
             (operation.status_processing? || operation.status_uncertain?)
        return :not_pending
      end

      token = client.token.fetch("access_token")
      issuer_id = client.issuer_id(access_token: token)
      result = client.search_invoices(
        access_token: token,
        issuer_id: issuer_id,
        from: (operation.started_at || operation.created_at).beginning_of_day.to_i - SEARCH_DAYS_BEFORE.days.to_i,
        to: (Time.current + SEARCH_DAYS_AFTER.days).to_i,
        take: SEARCH_TAKE
      )
      rows = result.is_a?(Hash) ? result["resumenComprobante"] : nil
      raise Error, I18n.t("cfdi_invoices.cancellation.invalid_response") unless rows.is_a?(Array)

      provider_invoice = rows.find do |item|
        item.is_a?(Hash) && item["uuid"].to_s.casecmp?(invoice.uuid)
      end
      return record_not_found(operation.id) unless provider_invoice

      response = provider_invoice.merge(
        "esValido" => true,
        "subEstatusId" => provider_invoice["subestatusId"] || provider_invoice["subEstatusId"]
      )
      text = "#{provider_invoice['subestatus']} #{provider_invoice['descripcion']}".downcase
      if text.match?(/\bcancelad[oa]\b/)
        CfdiCancelLifecycle.confirm(operation.id, response: response, trigger: "auto_reconcile_cancel")
      elsif text.match?(/espera cancel|proceso de cancel/)
        CfdiCancelLifecycle.mark_pending(operation.id, response: response)
      elsif text.match?(/cancelaci[oó]n rechazada|cancel.*rechazad|receptor.*rechaz/)
        CfdiCancelLifecycle.reject(operation.id, response: response)
      else
        CfdiIssueLifecycle.with_locked_records(operation.id) do |locked_invoice, locked_operation|
          locked_operation.update!(response_snapshot: CfdiCancelLifecycle.provider_diagnostics(response))
          locked_invoice.events.create!(
            cfdi_invoice_operation: locked_operation,
            kind: "cancel_reconcile_unknown",
            details: { "uuid" => invoice.uuid }
          )
        end
        :unknown
      end
    end

    def self.record_not_found(operation_id)
      CfdiIssueLifecycle.with_locked_records(operation_id) do |invoice, operation|
        invoice.events.create!(cfdi_invoice_operation: operation, kind: "cancel_reconcile_not_found")
      end
      :not_found
    end
    private_class_method :record_not_found
  end
end
