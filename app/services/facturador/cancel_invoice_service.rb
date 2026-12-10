module Facturador
  class CancelInvoiceService
    class Error < StandardError; end

    def self.call(operation_id:, client:)
      operation = CfdiInvoiceOperation.find(operation_id)
      raise Error, I18n.t("cfdi_invoices.cancellation.invalid_operation") unless operation.kind_cancel?
      invoice = operation.cfdi_invoice
      return :not_pending unless invoice.status_cancel_pending? && operation.status_pending?

      token = client.token.fetch("access_token")
      issuer_id = client.issuer_id(access_token: token)
      claim = CfdiCancelLifecycle.claim(operation_id)
      return claim unless claim == :claimed

      response = nil
      begin
        response = client.cancel(
          access_token: token,
          issuer_id: issuer_id,
          uuid: invoice.uuid,
          motive: invoice.cancellation_motive,
          replacement_uuid: invoice.replacement_uuid
        )
        if CfdiCancelLifecycle.cancelled_response?(response)
          CfdiCancelLifecycle.confirm(operation_id, response: response)
        elsif CfdiCancelLifecycle.pending_response?(response)
          CfdiCancelLifecycle.mark_pending(operation_id, response: response)
        elsif response.is_a?(Hash) && response["esValido"] == false
          CfdiCancelLifecycle.reject(operation_id, response: response)
        else
          CfdiCancelLifecycle.mark_uncertain(operation_id)
        end
      rescue Facturador::Client::ConfigurationError
        CfdiCancelLifecycle.reject(operation_id, response: response,
                                   message: I18n.t("cfdi_invoices.cancellation.disabled"))
        raise
      rescue Facturador::Client::HttpError => error
        CfdiCancelLifecycle.mark_uncertain(operation_id, error: error)
        raise
      rescue Facturador::Client::Error, CfdiCancelLifecycle::Error
        CfdiCancelLifecycle.mark_uncertain(operation_id)
        raise
      rescue StandardError
        CfdiCancelLifecycle.mark_uncertain(operation_id)
        raise
      end
    end
  end
end
