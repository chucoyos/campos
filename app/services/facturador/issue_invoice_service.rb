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
  end
end
