class CfdiSendInvoiceEmailJob < ApplicationJob
  queue_as :default

  def perform(operation_id)
    return :disabled unless CfdiEmailOutbox.enabled?

    state, attempt_id = CfdiEmailOutbox.begin_preflight(operation_id)
    return state unless state == :started

    Facturador::SendInvoiceEmailService.call(operation_id: operation_id, client: Facturador::Client.from_env)
  rescue CfdiEmailLifecycle::Error => error
    CfdiEmailOutbox.block_inconsistent(operation_id, requester_revoked: error.is_a?(CfdiEmailLifecycle::RequesterRevoked))
    raise
  rescue Facturador::Client::Error, Facturador::SendInvoiceEmailService::Error,
         Facturador::InvoiceEmailPayloadBuilder::Error
    record_preflight_failure(operation_id, attempt_id) if attempt_id
    raise
  end

  private

  def record_preflight_failure(operation_id, attempt_id)
    CfdiEmailOutbox.record_preflight_failure(operation_id, attempt_id)
  rescue CfdiEmailLifecycle::Error => error
    CfdiEmailOutbox.block_inconsistent(operation_id, requester_revoked: error.is_a?(CfdiEmailLifecycle::RequesterRevoked))
    raise
  end
end
