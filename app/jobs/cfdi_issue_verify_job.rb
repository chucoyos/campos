class CfdiIssueVerifyJob < ApplicationJob
  queue_as :default

  INTERVAL = 6.seconds
  TIMEOUT = 5.minutes

  def perform(operation_id, deadline_iso)
    operation = CfdiInvoiceOperation.find_by(id: operation_id)
    return unless operation&.kind_issue? && operation.status_uncertain?

    invoice = operation.cfdi_invoice
    return unless invoice.status_uncertain?

    deadline = Time.zone.parse(deadline_iso)
    result = begin
      Facturador::ReconcileUncertainIssueService.auto_link!(invoice: invoice, client: Facturador::Client.from_env)
    rescue Facturador::Client::Error
      :provider_error
    end
    return if result == :confirmed

    if Time.current >= deadline
      invoice.events.create!(cfdi_invoice_operation: operation, kind: "issue_verify_timeout")
      invoice.touch
    else
      self.class.set(wait: INTERVAL).perform_later(operation_id, deadline_iso)
    end
  end
end
