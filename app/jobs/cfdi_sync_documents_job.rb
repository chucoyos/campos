class CfdiSyncDocumentsJob < ApplicationJob
  queue_as :default

  def perform(operation_id)
    return :disabled unless CfdiDocumentsOutbox.enabled?

    state, attempt_id = CfdiDocumentsOutbox.begin_attempt(operation_id)
    return state unless state == :started

    operation = CfdiInvoiceOperation.find(operation_id)
    Facturador::InvoiceDocumentSync.call(invoice_id: operation.cfdi_invoice_id)
    CfdiDocumentsOutbox.finish(operation_id, attempt_id)
  rescue StandardError => error
    CfdiDocumentsOutbox.finish(operation_id, attempt_id, error: true) if attempt_id
    Rails.logger.error("Falló la sincronización de documentos CFDI #{operation_id}: #{error.class}")
    raise
  end
end
