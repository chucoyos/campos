require "rails_helper"

RSpec.describe Facturador::SendInvoiceEmailService do
  let(:customer) { create(:client) }
  let!(:profile) { create(:client_fiscal_profile, client: customer) }
  let(:invoice) do
    record = CfdiInvoice.create!(client: customer, created_by: create(:user, :admin),
                                 receiver_snapshot: profile.attributes.slice("rfc", "legal_name"),
                                 subtotal: 100, tax_amount: 16, total: 116)
    issue = record.operations.create!(kind: :issue, attempt: 1, operation_key: SecureRandom.uuid)
    CfdiIssueLifecycle.claim(issue.id)
    CfdiIssueLifecycle.confirm(issue.id, response: { "esValido" => true, "uuid" => SecureRandom.uuid, "idComprobante" => 123 })
    record.reload
  end
  let(:operation) { invoice.operations.find_by!(kind: :email) }
  let(:client) { instance_double(Facturador::Client) }
  let(:summary) do
    { "uuid" => invoice.uuid.upcase, "idResumenComprobante" => 99, "fecha" => "2026-01-02T12:00:00",
      "total" => BigDecimal("116.00"), "receptorRfc" => profile.rfc, "satTipoDeComprobante" => "I",
      "serie" => "A", "folio" => "123" }
  end

  before do
    allow(client).to receive(:ensure_email_enabled!)
    allow(client).to receive(:token).and_return({ "access_token" => "test-token" })
    allow(client).to receive(:issuer_id).and_return("123")
    allow(client).to receive(:invoice_summary) { { "resumenComprobante" => [ summary ] } }
    allow(client).to receive(:send_invoice_email).and_return({ "esValido" => true })
  end

  def deliver
    described_class.call(operation_id: operation.id, client: client)
  end

  it "envía solo al correo fiscal actual y conserva la solicitud antes del POST" do
    operation
    profile.update!(email: "nuevo@example.com")
    allow(client).to receive(:send_invoice_email) do |access_token:, issuer_id:, payload:|
      expect(access_token).to eq("test-token")
      expect(issuer_id).to eq("123")
      expect(payload).to include("para" => "nuevo@example.com", "cc" => "")
      expect(payload["cfdi"]).to include("uuid" => invoice.uuid, "idResumenComprobante" => 99, "total" => 116.0)
      expect(operation.reload.request_snapshot).to eq(payload)
      expect(operation).to be_status_processing
      { "esValido" => true }
    end
    expect(deliver).to eq(:sent)
    expect(deliver).to eq(:not_pending)
    expect(operation.reload).to be_status_succeeded
    expect(operation.response_snapshot).to eq("accepted" => true)
    expect(operation.request_snapshot.to_s).not_to include("test-token")
    expect(invoice.reload).to be_status_issued
    expect(invoice.events.pluck(:kind)).to include("email_started", "email_succeeded")
    expect(client).to have_received(:send_invoice_email).once
  end

  it "acepta también la respuesta literal true de la referencia" do
    allow(client).to receive(:send_invoice_email).and_return(true)
    expect(deliver).to eq(:sent)
  end

  it "registra el correo ausente o inválido sin afectar la factura ni contactar al proveedor" do
    operation
    profile.update_column(:email, "uno@example.com;otro@example.com")
    expect(deliver).to eq(:invalid_recipient)
    expect(operation.reload).to be_status_failed
    expect(operation.error_message).to eq(I18n.t("cfdi_invoices.email.invalid_recipient"))
    expect(invoice.reload).to be_status_issued
    expect(client).not_to have_received(:token)
    expect(client).not_to have_received(:send_invoice_email)
  end

  it "vuelve a validar el destinatario antes de reclamar la operación" do
    allow(client).to receive(:invoice_summary) do
      profile.update_column(:email, "no-es-email")
      { "resumenComprobante" => [ summary ] }
    end
    expect(deliver).to eq(:invalid_recipient)
    expect(operation.reload).to be_status_failed
    expect(client).not_to have_received(:send_invoice_email)
  end

  it "no envía ante fallos de consulta o resúmenes no verificables" do
    operation
    allow(client).to receive(:invoice_summary).and_raise(Facturador::Client::NetworkError)
    expect { deliver }.to raise_error(Facturador::Client::NetworkError)
    expect(operation.reload).to be_status_pending
    allow(client).to receive(:invoice_summary).and_return({ "resumenComprobante" => [] })
    expect { deliver }.to raise_error(described_class::Error)
    allow(client).to receive(:invoice_summary).and_return({ "resumenComprobante" => [ summary, summary ] })
    expect { deliver }.to raise_error(described_class::Error)
    allow(client).to receive(:invoice_summary).and_return({ "esValido" => false, "resumenComprobante" => [ summary ] })
    expect { deliver }.to raise_error(described_class::Error)
    expect(operation.reload).to be_status_pending
    expect(client).not_to have_received(:send_invoice_email)
  end

  it "rechaza resumen con receptor, importe, fecha o identificador incorrecto antes del POST" do
    operation
    [
      { "receptorRfc" => "OTRO010101AA1" }, { "total" => BigDecimal("116.01") },
      { "fecha" => "no-fecha" }, { "idResumenComprobante" => "../99" },
      { "satTipoDeComprobante" => "E" }, { "folio" => "A\nB" }
    ].each do |change|
      allow(client).to receive(:invoice_summary).and_return({ "resumenComprobante" => [ summary.merge(change) ] })
      expect { deliver }.to raise_error(Facturador::InvoiceEmailPayloadBuilder::Error)
    end
    expect(operation.reload).to be_status_pending
    expect(client).not_to have_received(:send_invoice_email)
  end

  it "mantiene incierto un timeout después del reclamo y no reenvía" do
    allow(client).to receive(:send_invoice_email).and_raise(Facturador::Client::NetworkError)
    expect { deliver }.to raise_error(Facturador::Client::NetworkError)
    expect(operation.reload).to be_status_uncertain
    expect(invoice.reload).to be_status_issued
    expect(deliver).to eq(:not_pending)
    expect(client).to have_received(:send_invoice_email).once
  end

  it "no considera enviadas respuestas ambiguas o contradictorias" do
    [ {}, false, { "esValido" => false }, { "esValido" => true, "errores" => [ "error" ] },
      { "esValido" => true, "ok" => false } ].each do |response|
      other = CfdiInvoice.create!(client: customer, created_by: invoice.created_by,
                                  receiver_snapshot: invoice.receiver_snapshot, subtotal: 100, tax_amount: 16, total: 116)
      issue = other.operations.create!(kind: :issue, attempt: 1, operation_key: SecureRandom.uuid)
      CfdiIssueLifecycle.claim(issue.id)
      CfdiIssueLifecycle.confirm(issue.id, response: { "esValido" => true, "uuid" => SecureRandom.uuid, "idComprobante" => 123 })
      other.reload
      email = other.operations.find_by!(kind: :email)
      allow(client).to receive(:invoice_summary).and_return({ "resumenComprobante" => [ summary.merge("uuid" => other.uuid) ] })
      allow(client).to receive(:send_invoice_email).and_return(response)
      expect { described_class.call(operation_id: email.id, client: client) }.to raise_error(described_class::Error)
      expect(email.reload).to be_status_uncertain
      expect(other.reload).to be_status_issued
    end
  end

  it "no procesa una operación duplicada ni reutiliza un reclamo previo" do
    operation
    invoice.operations.create!(kind: :email, attempt: 2, operation_key: SecureRandom.uuid)
    expect { deliver }.to raise_error(CfdiEmailLifecycle::Error)
    expect(client).not_to have_received(:token)
    expect(client).not_to have_received(:send_invoice_email)
  end

  it "no modifica la operación si el envío está deshabilitado" do
    allow(client).to receive(:ensure_email_enabled!).and_raise(Facturador::Client::ConfigurationError)
    expect { deliver }.to raise_error(Facturador::Client::ConfigurationError)
    expect(operation.reload).to be_status_pending
    expect(client).not_to have_received(:token)
  end

  it "marca un fallo seguro si se deshabilita el envío antes del POST" do
    allow(client).to receive(:send_invoice_email).and_raise(Facturador::Client::ConfigurationError)
    expect { deliver }.to raise_error(Facturador::Client::ConfigurationError)
    expect(operation.reload).to be_status_failed
    expect(invoice.reload).to be_status_issued
    expect(invoice.events.pluck(:kind)).to include("email_started", "email_disabled_before_post")
  end
end
