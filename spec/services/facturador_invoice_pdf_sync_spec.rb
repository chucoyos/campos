require "rails_helper"

RSpec.describe Facturador::InvoicePdfSync do
  let(:uuid) { SecureRandom.uuid }
  let(:invoice) do
    CfdiInvoice.create!(
      client: create(:client), created_by: create(:user, :admin),
      subtotal: 100, tax_amount: 16, total: 116,
      issuer_snapshot: { "rfc" => "GOYA780416GM0" },
      receiver_snapshot: { "rfc" => "EKU9003173C9" }
    ).tap do |record|
      record.claim!
      record.uuid = uuid
      record.provider_confirmation_verified = true
      record.confirm_issue!
    end
  end
  let(:client) do
    instance_double(Facturador::Client, generate_pdf: {}, pdf_url: "https://files.example.test/doc.pdf")
  end

  def sync
    described_class.call(invoice_id: invoice.id, client: client, access_token: "token", issuer_id: 123, actor: nil)
  end

  it "adjunta el PDF emitido y registra el evento de almacenamiento" do
    allow(client).to receive(:download_pdf).and_return("%PDF-1.7\n%%EOF")

    expect(sync).to eq(:synced)
    expect(invoice.reload.pdf_file).to be_attached
    expect(invoice.events.pluck(:kind)).to include("pdf_stored")
  end

  it "rechaza una descarga que no es PDF sin dejar archivo adjunto" do
    allow(client).to receive(:download_pdf).and_return("<html>error</html>")

    expect { sync }.to raise_error(described_class::Error, I18n.t("cfdi_invoices.documents.invalid_pdf"))
    expect(invoice.reload.pdf_file).not_to be_attached
    expect(invoice.events.pluck(:kind)).not_to include("pdf_stored")
  end
end
