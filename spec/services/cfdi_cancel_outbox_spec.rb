require "rails_helper"

RSpec.describe CfdiCancelOutbox, type: :service do
  include ActiveJob::TestHelper

  let(:admin) { create(:user, :admin) }
  let(:profile) { create(:client_fiscal_profile) }
  let(:invoice) do
    CfdiInvoice.create!(
      client: profile.client,
      created_by: admin,
      receiver_snapshot: profile.attributes.slice("rfc", "legal_name"),
      subtotal: 100,
      tax_amount: 16,
      total: 116
    )
  end

  before do
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with("FACTURADOR_CANCEL_OUTBOX_ENABLED").and_return("true")
    allow(ENV).to receive(:[]).with("FACTURADOR_CANCEL_ENABLED").and_return("true")
  end

  def issue!(record)
    operation = record.operations.create!(kind: :issue, attempt: 1, operation_key: SecureRandom.uuid)
    CfdiIssueLifecycle.claim(operation.id)
    CfdiIssueLifecycle.confirm(operation.id,
                               response: { "esValido" => true, "uuid" => SecureRandom.uuid, "idComprobante" => 123 })
    record.reload
  end

  it "registra una sola solicitud y permite encolarla de inmediato" do
    issue!(invoice)
    operation = described_class.request(
      invoice_id: invoice.id,
      actor: admin,
      lock_version: invoice.lock_version,
      motive: "03"
    )

    expect(invoice.reload).to be_status_cancel_pending
    expect(operation).to be_kind_cancel
    expect(operation.request_snapshot).to eq("motivo" => "03")
    expect(operation.events.pluck(:kind)).to contain_exactly("cancel_requested")
    expect {
      described_class.enqueue_now(operation.id)
    }.to have_enqueued_job(CfdiCancelInvoiceJob).with(operation.id)
    expect(described_class.enqueue_now(operation.id)).to be(false)
  end

  it "valida el motivo y exige sustituto solo para 01" do
    issue!(invoice)
    expect {
      described_class.request(
        invoice_id: invoice.id, actor: admin, lock_version: invoice.lock_version, motive: "01"
      )
    }.to raise_error(described_class::Error, I18n.t("cfdi_invoices.cancellation.replacement_required"))
    replacement = SecureRandom.uuid
    operation = described_class.request(
      invoice_id: invoice.id, actor: admin, lock_version: invoice.lock_version,
      motive: "01", replacement_uuid: replacement
    )
    expect(operation.request_snapshot).to include("motivo" => "01", "folioSustitucion" => replacement)
  end
end
