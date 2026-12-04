module Facturador
  class SendInvoiceEmailService
    class Error < StandardError; end

    def self.call(operation_id:, client:)
      operation = CfdiInvoiceOperation.find(operation_id)
      raise Error, I18n.t("cfdi_invoices.email.invalid_operation") unless operation.kind_email?
      invoice = operation.cfdi_invoice
      return :not_pending unless operation.status_pending? && invoice.status_issued?

      client.ensure_email_enabled!
      recipient_state = CfdiEmailLifecycle.check_recipient(operation_id)
      return recipient_state unless recipient_state == :valid

      token = client.token.fetch("access_token")
      issuer_id = client.issuer_id(access_token: token)
      issued_at = invoice.events.where(kind: "issue_succeeded").minimum(:created_at) || invoice.created_at
      response = client.invoice_summary(access_token: token, issuer_id: issuer_id, uuid: invoice.uuid,
                                        from: [ issued_at.to_i - 2.days.to_i, 0 ].max, to: Time.current.to_i)
      summaries = response["resumenComprobante"] if response.is_a?(Hash)
      unless summaries.is_a?(Array) && response["errores"].blank? && response["errors"].blank? &&
             %w[esValido valido success ok].all? { |key| !response.key?(key) || response[key] == true }
        raise Error, I18n.t("cfdi_invoices.email.invalid_summary")
      end
      matches = summaries.select do |item|
        item.is_a?(Hash) && item["uuid"].is_a?(String) && item["uuid"].casecmp?(invoice.uuid)
      end
      raise Error, I18n.t("cfdi_invoices.email.invalid_summary") unless matches.one?

      payload = CfdiEmailLifecycle.claim(operation_id, summary: matches.first)
      return payload unless payload.is_a?(Hash)

      begin
        response = client.send_invoice_email(access_token: token, issuer_id: issuer_id, payload: payload)
        raise Error, I18n.t("cfdi_invoices.email.uncertain") unless accepted?(response)

        CfdiEmailLifecycle.confirm(operation_id)
      rescue Client::ConfigurationError
        CfdiEmailLifecycle.reject_disabled(operation_id)
        raise
      rescue Client::Error, Error
        CfdiEmailLifecycle.mark_uncertain(operation_id)
        raise
      end
    end

    def self.accepted?(response)
      return true if response == true
      response.is_a?(Hash) && response["esValido"] == true &&
        response["errores"].blank? && response["errors"].blank? &&
        %w[valido success ok].all? { |key| !response.key?(key) || response[key] == true }
    end
    private_class_method :accepted?
  end
end
