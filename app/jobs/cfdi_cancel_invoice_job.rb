class CfdiCancelInvoiceJob < ApplicationJob
  queue_as :default

  def perform(operation_id)
    return :disabled unless CfdiCancelOutbox.enabled?

    state, attempt_id, = CfdiCancelOutbox.begin_preflight(operation_id)
    return state unless state == :started

    Facturador::CancelInvoiceService.call(operation_id: operation_id, client: Facturador::Client.from_env)
  rescue CfdiCancelLifecycle::Error => error
    CfdiCancelOutbox.block_inconsistent(operation_id)
    raise error
  rescue Facturador::Client::Error, Facturador::CancelInvoiceService::Error, ArgumentError
    CfdiCancelOutbox.record_preflight_failure(operation_id, attempt_id) if attempt_id
    raise
  end
end
