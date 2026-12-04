require "rails_helper"

RSpec.describe Facturador::InvoicePayloadBuilder do
  let(:admin) { create(:user, :admin) }
  let(:client) { create(:client) }
  let!(:profile) { create(:client_fiscal_profile, client: client) }
  let(:taxed) { ServiceCatalogItem.find_by!(kind: "truck_to_yard") }
  let(:untaxed) { ServiceCatalogItem.find_by!(kind: "yard_to_truck").tap { |item| item.update!(tax_object: "01") } }
  let(:issuer) { { "rfc" => "GOYA780416GM0", "legal_name" => "EMPRESA DEMOSTRACION", "tax_regime_code" => "612", "postal_code" => "77500" } }
  let(:issued_at) { Time.zone.local(2026, 12, 3, 10, 30) }
  let(:invoice) do
    CfdiInvoicePreparation.call(actor: admin, client_id: client.id, lines: [
      { service_catalog_item_id: taxed.id, description: "Maniobra camión", quantity: "3", unit_price: "100.00" },
      { service_catalog_item_id: untaxed.id, description: "Otro servicio", quantity: "1", unit_price: "20.00" }
    ]).tap(&:claim!)
  end

  before do
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with("FACTURADOR_SERIE").and_return("Sin Serie")
  end

  def build_payload
    described_class.call(invoice: invoice, issuer: issuer, issued_at: issued_at)
  end

  it "construye conceptos 01 y 02, impuestos y totales coherentes" do
    payload = build_payload
    expect(payload).to include(version: "4.0", fecha: "2026-12-03T10:30:00", subTotal: 320.0, total: 368.0, moneda: "MXN")
    expect(payload[:receptor]).to include(rfc: profile.rfc, usoCFDI: profile.cfdi_use_code)
    first, second = payload[:conceptos]
    expect(first).to include(cantidad: 3, descripcion: "Maniobra camion", objetoImp: "02", importe: 300.0)
    expect(first[:impuestos][:traslados].first).to include(base: 300.0, tasaOCuota: "0.160000", importe: 48.0)
    expect(second).to include(objetoImp: "01", importe: 20.0)
    expect(second).not_to have_key(:impuestos)
    expect(payload[:impuestos][:totalImpuestosTrasladados]).to eq(48.0)
    expect(payload[:impuestos][:traslados].first[:base]).to eq(300.0)
  end

  it "rechaza importes alterados sin ajustarlos silenciosamente" do
    invoice.lines.load
    line = invoice.lines.first
    line.tax_amount = 15
    line.total = 315
    expect { build_payload }.to raise_error(described_class::Error)
  end

  it "rechaza un emisor incompleto" do
    issuer.delete("rfc")
    expect { build_payload }.to raise_error(described_class::Error)
  end

  it "envía la serie configurada y rechaza cuando falta" do
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with("FACTURADOR_SERIE").and_return("Sin Serie")
    expect(build_payload[:serie]).to eq("Sin Serie")
    expect(build_payload[:descripcionFacturador]).to eq("Factura")
    allow(ENV).to receive(:[]).with("FACTURADOR_SERIE").and_return(nil)
    expect { build_payload }.to raise_error(described_class::Error)
  end

  it "no prepara una factura que todavía no ha sido reclamada" do
    invoice.reject!
    invoice.retry_rejected!
    expect { build_payload }.to raise_error(described_class::Error)
  end

  it "rechaza importes que pierden centavos al convertirlos a número JSON" do
    invoice.reject!
    invoice.retry_rejected!
    invoice.lines.load
    line = invoice.lines.first
    line.quantity = 800_001
    line.unit_price = BigDecimal("9999999999.99")
    CfdiInvoiceEstimate.call(invoice)
    invoice.claim
    expect { build_payload }.to raise_error(described_class::Error)
  end
end
