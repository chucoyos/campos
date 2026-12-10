class CfdiCancelReconcileJob < ApplicationJob
  queue_as :default

  BATCH_SIZE = 100

  def perform(invoice_id = nil)
    return :disabled unless CfdiCancelOutbox.enabled?

    candidates(invoice_id).each do |id|
      Facturador::ReconcileCancellationService.call(invoice_id: id, client: Facturador::Client.from_env)
    rescue Facturador::Client::Error, Facturador::ReconcileCancellationService::Error => error
      Rails.logger.warn("No se pudo conciliar cancelación CFDI #{id}: #{error.class}")
    end
  end

  private

  def candidates(invoice_id)
    return CfdiInvoice.where(id: invoice_id).limit(1).pluck(:id) if invoice_id

    CfdiInvoice.where(status: :cancel_pending).order(:id).limit(BATCH_SIZE).pluck(:id)
  end
end
