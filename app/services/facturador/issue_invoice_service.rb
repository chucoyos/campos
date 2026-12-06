module Facturador
  class IssueInvoiceService
    class Error < StandardError; end

    def self.call(operation_id:, client:, issuer:, issued_at: Time.current, request_event_id: nil)
      operation = CfdiInvoiceOperation.find(operation_id)
      raise Error, I18n.t("cfdi_invoices.issue.invalid_operation") unless operation.kind_issue?
      return :not_pending unless operation.status_pending? && operation.cfdi_invoice.status_queued?

      client.ensure_issue_enabled!
      token = client.token.fetch("access_token")
      issuer_id = client.issuer_id(access_token: token, expected_rfc: issuer["rfc"])
      return :not_pending unless CfdiIssueLifecycle.claim(operation_id, request_event_id: request_event_id) == :claimed

      invoice = CfdiInvoice.find(operation.cfdi_invoice_id)
      begin
        payload = InvoicePayloadBuilder.call(invoice: invoice, issuer: issuer, issued_at: issued_at)
        CfdiIssueLifecycle.record_request(operation_id, issuer: issuer, payload: payload)
      rescue InvoicePayloadBuilder::Error
        CfdiIssueLifecycle.reject_preflight(operation_id)
        raise
      end

      response = nil
      begin
        response = client.issue(access_token: token, issuer_id: issuer_id, payload: payload)
        if response.is_a?(Hash) && response["esValido"] == false && response["uuid"].blank?
          CfdiIssueLifecycle.reject_issue(operation_id, response: response)
          return :rejected
        end

        response = with_folio(response, client: client, token: token, issuer_id: issuer_id) if confirmed_response?(response)
        CfdiIssueLifecycle.confirm(operation_id, response: response)
      rescue Client::ConfigurationError
        CfdiIssueLifecycle.reject_preflight(operation_id, message: I18n.t("cfdi_invoices.provider.issue_disabled"))
        raise
      rescue Client::HttpError => e
        CfdiIssueLifecycle.mark_uncertain(operation_id, response: { "httpStatus" => e.status, "body" => e.body })
        raise
      rescue Client::Error, CfdiIssueLifecycle::Error
        CfdiIssueLifecycle.mark_uncertain(operation_id, response: response)
        raise
      end
    end

    def self.confirmed_response?(response)
      response.is_a?(Hash) && response["esValido"] == true && response["uuid"].is_a?(String)
    end

    # La respuesta de emisión no trae folio; se obtiene de la búsqueda. Un fallo aquí no debe
    # afectar la emisión ya timbrada, por eso no se propaga.
    def self.with_folio(response, client:, token:, issuer_id:)
      folio = lookup_folio(client: client, token: token, issuer_id: issuer_id, uuid: response["uuid"].downcase)
      folio ? response.merge("folio" => folio) : response
    rescue StandardError => e
      Rails.logger.warn("Facturador: no se pudo obtener el folio del CFDI (#{e.class})")
      response
    end

    def self.lookup_folio(client:, token:, issuer_id:, uuid:)
      result = client.search_invoices(
        access_token: token,
        issuer_id: issuer_id,
        from: (Time.current.beginning_of_day - 1.day).to_i,
        to: (Time.current + 1.day).to_i,
        take: 100
      )
      rows = result.is_a?(Hash) ? result["resumenComprobante"] : nil
      return unless rows.is_a?(Array)

      row = rows.find { |item| item.is_a?(Hash) && item["uuid"].to_s.downcase == uuid }
      row["folio"].to_s if row && row["serie"].to_s == ENV["FACTURADOR_SERIE"].to_s && row["folio"].present?
    end
  end
end
