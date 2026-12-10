require "rails_helper"

RSpec.describe Facturador::CancelInvoiceService, type: :service do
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
    allow(client).to receive(:token).and_return("access_token" => "token")
    allow(client).to receive(:issuer_id).and_return("123")
  end

  it "envía motivo y UUID al proveedor" do
    allow(client).to receive(:cancel).and_return(
      "esValido" => true, "uuid" => invoice.uuid, "subEstatusId" => 3, "descripcion" => "Cancelado (Directo)"
    )
    described_class.call(operation_id: operation.id, client: client)
    expect(client).to have_received(:cancel).with(
      access_token: "token", issuer_id: "123", uuid: invoice.uuid, motive: "02", replacement_uuid: nil
    )
  end

  it "marca incierta una respuesta 2xx desconocida en lugar de suponer rechazo" do
    allow(client).to receive(:cancel).and_return("esValido" => true, "subEstatusId" => 9, "uuid" => invoice.uuid)
    expect(described_class.call(operation_id: operation.id, client: client)).to eq(:uncertain)
    expect(invoice.reload).to be_status_cancel_pending
    expect(operation.reload).to be_status_uncertain
  end

  it "conserva una respuesta duplicada FAC092 como cancelación pendiente" do
    allow(client).to receive(:cancel).and_return(
      "esValido" => false, "uuid" => invoice.uuid,
      "errores" => [ { "codigo" => "FAC092", "mensaje" => "En proceso de cancelación" } ]
    )
    expect(described_class.call(operation_id: operation.id, client: client)).to eq(:pending)
    expect(invoice.reload).to be_status_cancel_pending
    expect(operation.reload).to be_status_uncertain
  end
end
