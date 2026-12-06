require "rails_helper"

RSpec.describe Facturador::ReconcileUncertainIssueService do
  let(:invoice) do
    CfdiInvoice.create!(client: create(:client), created_by: create(:user, :admin),
                        subtotal: 200, tax_amount: 32, total: 232)
  end
  let(:operation) { invoice.operations.create!(kind: :issue, attempt: 1, operation_key: SecureRandom.uuid) }
  let(:client) { instance_double(Facturador::Client) }
  let(:uuid) { "AE9C9769-A76B-4D1D-B68A-5CAE9B84C82B" }
  let(:row) do
    { "serie" => "MZ", "folio" => "54", "uuid" => uuid, "estatus" => "Emitido",
      "fecha" => Time.current.iso8601, "total" => 232.0, "idResumenComprobante" => 9572 }
  end

  before do
    ENV["FACTURADOR_SERIE"] = "MZ"
    allow(client).to receive(:token).and_return({ "access_token" => "token" })
    allow(client).to receive(:issuer_id).and_return("123")
    allow(client).to receive(:search_invoices).and_return({ "resumenComprobante" => [ row ] })
  end

  def uncertain_invoice!
    invoice.update!(status: "uncertain")
    operation.update!(status: "uncertain", started_at: 10.minutes.ago)
  end

  after { ENV.delete("FACTURADOR_SERIE") }

  it "lista solo comprobantes emitidos de la serie y total de la factura sin registrar nada" do
    uncertain_invoice!
    other_total = row.merge("uuid" => SecureRandom.uuid, "total" => 999.0)
    allow(client).to receive(:search_invoices).and_return({ "resumenComprobante" => [ row, other_total ] })

    candidates = described_class.candidates(invoice: invoice, client: client)

    expect(candidates.map { |item| item[:uuid] }).to eq([ uuid.downcase ])
    expect(invoice.events).to be_empty
    expect(invoice.reload).to be_status_uncertain
  end

  it "no lista comprobantes ya registrados en Campos" do
    uncertain_invoice!
    CfdiInvoice.create!(client: create(:client), created_by: create(:user, :admin), subtotal: 1, tax_amount: 0.16,
                        total: 1.16, status: "issued", uuid: uuid, provider_id: "1", provider_confirmation_verified: true)
    expect(described_class.candidates(invoice: invoice, client: client)).to be_empty
  end

  it "vincula el UUID confirmado y deja la factura emitida y la operación exitosa" do
    uncertain_invoice!
    described_class.link!(invoice: invoice, client: client, uuid: uuid)

    expect(invoice.reload).to have_attributes(status: "issued", uuid: uuid.downcase, provider_id: "9572")
    expect(operation.reload).to be_status_succeeded
    expect(operation.response_snapshot).to include("folio" => anything)
  end

  it "rechaza vincular un UUID que no es candidato" do
    uncertain_invoice!
    expect { described_class.link!(invoice: invoice, client: client, uuid: SecureRandom.uuid) }
      .to raise_error(described_class::Error)
    expect(invoice.reload).to be_status_uncertain
  end

  it "no concilia una factura que no está en emisión incierta" do
    expect { described_class.candidates(invoice: invoice, client: client) }.to raise_error(described_class::Error)
  end

  describe ".auto_link!" do
    it "confirma cuando hay exactamente un comprobante dentro de la ventana" do
      uncertain_invoice!
      expect(described_class.auto_link!(invoice: invoice, client: client)).to eq(:confirmed)
      expect(invoice.reload).to be_status_issued
    end

    it "no confirma si hay varios candidatos" do
      uncertain_invoice!
      other = row.merge("uuid" => SecureRandom.uuid)
      allow(client).to receive(:search_invoices).and_return({ "resumenComprobante" => [ row, other ] })
      expect(described_class.auto_link!(invoice: invoice, client: client)).to eq(:ambiguous)
      expect(invoice.reload).to be_status_uncertain
    end

    it "no confirma un comprobante fuera de la ventana de fecha" do
      uncertain_invoice!
      old = row.merge("fecha" => 2.days.ago.iso8601)
      allow(client).to receive(:search_invoices).and_return({ "resumenComprobante" => [ old ] })
      expect(described_class.auto_link!(invoice: invoice, client: client)).to eq(:no_match)
      expect(invoice.reload).to be_status_uncertain
    end
  end
end
