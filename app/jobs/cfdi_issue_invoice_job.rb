class CfdiIssueInvoiceJob < ApplicationJob
  queue_as :default

  def perform(operation_id)
    return :disabled unless CfdiIssueOutbox.enabled?

    state, attempt_id, request_event_id = CfdiIssueOutbox.begin_preflight(operation_id)
    return state unless state == :started

    issuer = CfdiInvoiceOperation.find(operation_id).cfdi_invoice.issuer_snapshot
    unless issuer.is_a?(Hash) && CfdiIssueOutbox::ISSUER_ENV.keys.all? { |key| issuer[key].is_a?(String) && issuer[key].present? }
      raise Facturador::Client::ConfigurationError, I18n.t("cfdi_invoices.provider.missing_issuer")
    end

    Facturador::IssueInvoiceService.call(operation_id: operation_id, client: Facturador::Client.from_env,
                                       issuer: issuer, request_event_id: request_event_id)
  rescue Facturador::Client::Error, CfdiIssueLifecycle::Error
    CfdiIssueOutbox.record_preflight_failure(operation_id, attempt_id) if attempt_id
    raise
  end
end
