require "rails_helper"

RSpec.describe Facturador::IssueInvoiceService do
  let(:admin) { create(:user, :admin) }
  let(:customer) { create(:client) }
  let!(:profile) { create(:client_fiscal_profile, client: customer) }
  let(:catalog_item) { ServiceCatalogItem.find_by!(kind: "truck_to_yard") }
  let(:invoice) do
    CfdiInvoicePreparation.call(actor: admin, client_id: customer.id, lines: [
      { service_catalog_item_id: catalog_item.id, description: "Maniobra", quantity: "1", unit_price: "100" }
    ])
  end
  let(:operation) { invoice.operations.sole }
  let(:client) { instance_double(Facturador::Client) }
  let(:issuer) { { "rfc" => "GOYA780416GM0", "legal_name" => "EMPRESA DEMOSTRACION", "tax_regime_code" => "612", "postal_code" => "77500" } }
  let(:uuid) { SecureRandom.uuid }

  before do
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with("FACTURADOR_SERIE").and_return("Sin Serie")
    allow(client).to receive(:ensure_issue_enabled!)
    allow(client).to receive(:token).and_return({ "access_token" => "test-token" })
    allow(client).to receive(:issuer_id).and_return("123")
    allow(client).to receive(:issue)
    allow(client).to receive(:search_invoices).and_return({ "resumenComprobante" => [] })
  end

  def issue
    described_class.call(operation_id: operation.id, client: client, issuer: issuer)
  end

  it "guarda el folio encontrado en la búsqueda de la serie configurada" do
    allow(client).to receive(:issue).and_return({ "esValido" => true, "uuid" => uuid, "idComprobante" => 987 })
    allow(client).to receive(:search_invoices).and_return({
      "resumenComprobante" => [ { "uuid" => uuid.upcase, "serie" => "Sin Serie", "folio" => "55" } ]
    })
    expect(issue).to eq(:confirmed)
    expect(operation.reload.response_snapshot).to include("folio" => "55")
  end

  it "confirma la emisión sin folio si la búsqueda falla" do
    allow(client).to receive(:issue).and_return({ "esValido" => true, "uuid" => uuid, "idComprobante" => 987 })
    allow(client).to receive(:search_invoices).and_raise(Facturador::Client::NetworkError, "fallo de red")
    expect(issue).to eq(:confirmed)
    expect(invoice.reload).to be_status_issued
    expect(operation.reload.response_snapshot).not_to have_key("folio")
  end

  it "registra el payload antes del envío y confirma la respuesta una sola vez" do
    allow(client).to receive(:issue) do |access_token:, issuer_id:, payload:|
      expect(access_token).to eq("test-token")
      expect(issuer_id).to eq("123")
      expect(operation.reload.request_snapshot["conceptos"]).to be_present
      expect(invoice.reload.issuer_snapshot["rfc"]).to eq(issuer["rfc"])
      expect(payload[:total]).to eq(116.0)
      { "esValido" => true, "uuid" => uuid, "idComprobante" => 987 }
    end
    expect(issue).to eq(:confirmed)
    expect(issue).to eq(:not_pending)
    expect(client).to have_received(:issuer_id).with(access_token: "test-token", expected_rfc: issuer["rfc"]).once
    expect(client).to have_received(:issue).once
    expect(invoice.reload).to be_status_issued
    expect(invoice.operations.where(status: "pending").pluck(:kind)).to match_array(%w[email sync_documents])
    expect(operation.reload.request_snapshot.to_s).not_to include("test-token")
  end

  it "emite la última versión completa cuando la edición ganó antes del reclamo" do
    issue_operation = operation
    CfdiInvoicePreparation.update(
      actor: admin, invoice_id: invoice.id, lock_version: invoice.lock_version, client_id: customer.id,
      lines: [ { service_catalog_item_id: catalog_item.id, description: "Servicio corregido", quantity: "2", unit_price: "25.00" } ]
    )
    allow(client).to receive(:issue) do |access_token:, issuer_id:, payload:|
      expect(payload[:conceptos].sole).to include(descripcion: "Servicio corregido", cantidad: 2, valorUnitario: 25.0)
      expect(payload[:total]).to eq(58.0)
      { "esValido" => true, "uuid" => uuid, "idComprobante" => 987 }
    end
    expect(issue).to eq(:confirmed)
    expect(issue_operation.reload.request_snapshot["conceptos"].sole["descripcion"]).to eq("Servicio corregido")
  end

  it "bloquea un timeout posterior al envío sin reintentar" do
    allow(client).to receive(:issue).and_raise(Facturador::Client::NetworkError, "fallo de red")
    expect { issue }.to raise_error(Facturador::Client::NetworkError)
    expect(invoice.reload).to be_status_uncertain
    expect(operation.reload).to be_status_uncertain
    expect(issue).to eq(:not_pending)
    expect(client).to have_received(:issue).once
  end

  it "marca como rechazada una respuesta del proveedor sin UUID y conserva el diagnóstico" do
    allow(client).to receive(:issue).and_return({ "esValido" => false, "errores" => [ { "codigo" => "FAC119" } ] })
    expect(issue).to eq(:rejected)
    expect(invoice.reload).to be_status_rejected
    expect(operation.reload).to be_status_failed
    expect(operation.error_message).to eq(I18n.t("cfdi_invoices.issue.provider_rejected"))
    expect(operation.response_snapshot).to include("esValido" => false)
    expect(operation.response_snapshot["errores"]).to include("FAC119")
    expect(invoice.events.pluck(:kind)).to include("issue_rejected")
  end

  it "conserva el estado y el cuerpo de un error HTTP posterior al envío" do
    allow(client).to receive(:issue).and_raise(Facturador::Client::HttpError.new(500, '{"errores":"Fallo interno"}'))
    expect { issue }.to raise_error(Facturador::Client::HttpError)
    expect(operation.reload).to be_status_uncertain
    expect(operation.response_snapshot).to eq("httpStatus" => 500, "body" => '{"errores":"Fallo interno"}')
  end

  it "deja pendiente una falla de autenticación anterior al reclamo" do
    allow(client).to receive(:token).and_raise(Facturador::Client::NetworkError, "fallo de red")
    expect { issue }.to raise_error(Facturador::Client::NetworkError)
    expect(invoice.reload).to be_status_queued
    expect(operation.reload).to be_status_pending
    expect(client).not_to have_received(:issue)
  end

  it "no reclama ni envía cuando la cuenta autenticada no corresponde al emisor" do
    allow(client).to receive(:issuer_id).and_raise(Facturador::Client::ResponseError, "RFC distinto")
    expect { issue }.to raise_error(Facturador::Client::ResponseError)
    expect(invoice.reload).to be_status_queued
    expect(operation.reload).to be_status_pending
    expect(client).not_to have_received(:issue)
  end

  it "permite corregir datos inválidos cuando todavía no se ha enviado al proveedor" do
    issuer.delete("rfc")
    expect { issue }.to raise_error(Facturador::InvoicePayloadBuilder::Error)
    expect(invoice.reload).to be_status_rejected
    expect(operation.reload).to be_status_failed
    expect(client).not_to have_received(:issue)
  end
end
