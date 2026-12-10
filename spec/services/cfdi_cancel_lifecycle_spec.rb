require "rails_helper"

RSpec.describe CfdiCancelLifecycle, type: :service do
  include ActiveJob::TestHelper

  let(:admin) { create(:user, :admin) }
  let(:profile) { create(:client_fiscal_profile) }
  let(:invoice) do
    record = CfdiInvoice.create!(
      client: profile.client, created_by: admin,
      receiver_snapshot: profile.attributes.slice("rfc", "legal_name"),
      subtotal: 100, tax_amount: 16, total: 116
    )
    issue = record.operations.create!(kind: :issue, attempt: 1, operation_key: SecureRandom.uuid)
    CfdiIssueLifecycle.claim(issue.id)
    CfdiIssueLifecycle.confirm(issue.id,
                               response: { "esValido" => true, "uuid" => SecureRandom.uuid, "idComprobante" => 123 })
    record.reload
  end
  let(:operation) do
    CfdiCancelOutbox.request(
      invoice_id: invoice.id, actor: admin, lock_version: invoice.lock_version, motive: "02"
    )
  end

  before do
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with("FACTURADOR_CANCEL_OUTBOX_ENABLED").and_return("true")
    allow(ENV).to receive(:[]).with("FACTURADOR_CANCEL_ENABLED").and_return("true")
  end

  it "confirma cancelación directa, conserva el UUID y crea un correo automático único" do
    described_class.claim(operation.id)
    allow(CfdiEmailOutbox).to receive(:enqueue_now).and_return(true)
    described_class.confirm(
      operation.id,
      response: { "esValido" => true, "uuid" => invoice.uuid, "subEstatusId" => 3,
                  "descripcion" => "Cancelado (Directo)" }
    )

    expect(invoice.reload).to be_status_cancelled
    expect(invoice.cancelled_at).to be_present
    expect(operation.reload).to be_status_succeeded
    expect(invoice.operations.where(kind: :email).count).to eq(2)
    expect(invoice.events.where(kind: "email_cancel_requested").count).to eq(1)
    expect(CfdiEmailOutbox).to have_received(:enqueue_now).once
  end

  it "conserva cancel_pending cuando el receptor debe aceptar" do
    allow(Turbo::StreamsChannel).to receive(:broadcast_replace_to)
    described_class.claim(operation.id)
    described_class.mark_pending(
      operation.id,
      response: { "esValido" => true, "uuid" => invoice.uuid, "subEstatusId" => 4,
                  "descripcion" => "Emitido (Espera Cancelación)" }
    )

    expect(invoice.reload).to be_status_cancel_pending
    expect(operation.reload).to be_status_uncertain
    expect(invoice.events.where(kind: "email_cancel_requested")).to be_empty
    expect(Turbo::StreamsChannel).to have_received(:broadcast_replace_to).with(
      [ "cfdi_cancel", admin.id ],
      hash_including(target: "cfdi_cancel_progress")
    ).at_least(:once)
  end

  it "retira la factura del spinner después de quedar incierta" do
    described_class.claim(operation.id)
    described_class.mark_uncertain(operation.id)
    expect(CfdiInvoice.cancelling_for(admin.id)).to be_empty
  end

  it "vuelve a issued al recibir un rechazo definitivo" do
    described_class.claim(operation.id)
    described_class.reject(
      operation.id,
      response: { "esValido" => false, "descripcion" => "Solicitud rechazada" }
    )
    expect(invoice.reload).to be_status_issued
    expect(operation.reload).to be_status_failed
    expect(invoice.events.where(kind: "email_cancel_requested")).to be_empty
  end
end
