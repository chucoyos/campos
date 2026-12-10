require "rails_helper"

RSpec.describe Facturador::ReconcileCancellationService, type: :service do
  let(:admin) { create(:user, :admin) }
  let(:profile) { create(:client_fiscal_profile) }
  let(:client) { instance_double(Facturador::Client) }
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
    CfdiCancelOutbox.request(
      invoice_id: record.id, actor: admin, lock_version: record.lock_version, motive: "03"
    )
    cancellation = record.operations.where(kind: :cancel).last
    CfdiCancelLifecycle.claim(cancellation.id)
    CfdiCancelLifecycle.mark_pending(
      cancellation.id,
      response: { "esValido" => true, "uuid" => record.uuid, "subEstatusId" => 4,
                  "descripcion" => "Emitido (Espera Cancelación)" }
    )
    record.reload
  end
  let(:operation) { invoice.operations.where(kind: :cancel).last }

  before do
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with("FACTURADOR_CANCEL_OUTBOX_ENABLED").and_return("true")
    allow(ENV).to receive(:[]).with("FACTURADOR_CANCEL_ENABLED").and_return("true")
    allow(client).to receive(:token).and_return("access_token" => "token")
    allow(client).to receive(:issuer_id).and_return("123")
  end

  it "confirma la cancelación y crea el correo cuando el proveedor ya la muestra cancelada" do
    allow(CfdiEmailOutbox).to receive(:enqueue_now).and_return(true)
    allow(client).to receive(:search_invoices).and_return(
      "resumenComprobante" => [
        { "uuid" => invoice.uuid, "subestatus" => "Cancelado", "subestatusId" => 5,
          "descripcion" => "Cancelado (Aceptado)" }
      ]
    )

    expect(described_class.call(invoice_id: invoice.id, client: client)).to eq(:cancelled)
    expect(invoice.reload).to be_status_cancelled
    expect(operation.reload).to be_status_succeeded
    expect(invoice.events.where(kind: "email_cancel_requested")).to exist
  end

  it "conserva el bloqueo cuando el proveedor sigue esperando aceptación" do
    allow(client).to receive(:search_invoices).and_return(
      "resumenComprobante" => [
        { "uuid" => invoice.uuid, "subestatus" => "Emitido (Espera Cancelación)",
          "subestatusId" => 4 }
      ]
    )
    expect(described_class.call(invoice_id: invoice.id, client: client)).to eq(:pending)
    expect(invoice.reload).to be_status_cancel_pending
    expect(operation.reload).to be_status_uncertain
  end

  it "rechaza la solicitud pendiente y vuelve a emitida cuando el proveedor la rechaza" do
    allow(client).to receive(:search_invoices).and_return(
      "resumenComprobante" => [
        { "uuid" => invoice.uuid, "subestatus" => "Emitido (Cancelación Rechazada)",
          "subestatusId" => 6 }
      ]
    )
    expect(described_class.call(invoice_id: invoice.id, client: client)).to eq(:rejected)
    expect(invoice.reload).to be_status_issued
    expect(operation.reload).to be_status_failed
  end
end
