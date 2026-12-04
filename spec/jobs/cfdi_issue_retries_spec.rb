require "rails_helper"

RSpec.describe "Reintentos de emisión CFDI" do
  include ActiveSupport::Testing::TimeHelpers

  let(:admin) { create(:user, :admin) }
  let(:customer) { create(:client) }
  let!(:profile) { create(:client_fiscal_profile, client: customer) }
  let(:service) { ServiceCatalogItem.find_by!(kind: "truck_to_yard") }
  let(:invoice) do
    CfdiInvoicePreparation.call(actor: admin, client_id: customer.id, lines: [
      { service_catalog_item_id: service.id, description: "Maniobra", quantity: "1", unit_price: "100" }
    ])
  end
  let(:operation) { invoice.operations.sole }
  let(:client) { instance_double(Facturador::Client) }

  before do
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with("FACTURADOR_SERIE").and_return("Sin Serie")
    %w[FACTURADOR_OUTBOX_ENABLED FACTURADOR_ISSUE_ENABLED].each do |name|
      allow(ENV).to receive(:[]).with(name).and_return("true")
    end
    {
      "FACTURADOR_ISSUER_RFC" => "GOYA780416GM0",
      "FACTURADOR_ISSUER_NAME" => "EMPRESA DEMOSTRACION",
      "FACTURADOR_ISSUER_TAX_REGIME" => "612",
      "FACTURADOR_ISSUER_POSTAL_CODE" => "77500"
    }.each { |name, value| allow(ENV).to receive(:[]).with(name).and_return(value) }
    allow(Facturador::Client).to receive(:from_env).and_return(client)
    allow(client).to receive(:ensure_issue_enabled!)
    CfdiIssueOutbox.request(operation_id: operation.id, actor: admin, lock_version: invoice.lock_version,
                            issuer: CfdiIssueOutbox.configured_issuer)
  end

  after { travel_back }

  it "limita los errores de autenticación previos al envío a tres intentos" do
    allow(client).to receive(:token).and_raise(Facturador::Client::NetworkError, "secreto")
    CfdiIssueOutbox::MAX_PREFLIGHT_ATTEMPTS.times do
      expect { CfdiIssueInvoiceJob.perform_now(operation.id) }.to raise_error(Facturador::Client::NetworkError)
      travel CfdiIssueOutbox::RETRY_INTERVAL + 1.second
    end
    expect(CfdiIssueInvoiceJob.perform_now(operation.id)).to eq(:not_pending)
    expect(client).to have_received(:token).exactly(3).times
    expect(invoice.reload).to be_status_rejected
    expect(operation.reload).to be_status_failed
    expect(operation.error_message).not_to include("secreto")
  end

  it "no reintenta después de un resultado de emisión incierto" do
    allow(client).to receive(:token).and_return({ "access_token" => "test-token" })
    allow(client).to receive(:issuer_id).and_return("123")
    allow(client).to receive(:issue).and_raise(Facturador::Client::NetworkError, "secreto")
    expect { CfdiIssueInvoiceJob.perform_now(operation.id) }.to raise_error(Facturador::Client::NetworkError)
    travel CfdiIssueOutbox::RETRY_INTERVAL + 1.second
    expect(CfdiIssueInvoiceJob.perform_now(operation.id)).to eq(:not_pending)
    expect(client).to have_received(:issue).once
    expect(invoice.reload).to be_status_uncertain
    expect(operation.reload).to be_status_uncertain
  end

  it "revalida el permiso al reclamar y no envía si se revocó durante la autenticación" do
    allow(client).to receive(:token) do
      admin.update!(role: "grua")
      { "access_token" => "test-token" }
    end
    allow(client).to receive(:issuer_id).and_return("123")
    expect(client).not_to receive(:issue)
    expect { CfdiIssueInvoiceJob.perform_now(operation.id) }
      .to raise_error(CfdiIssueLifecycle::Error, I18n.t("cfdi_invoices.issue.requester_revoked"))
    expect(invoice.reload).to be_status_queued
    travel CfdiIssueOutbox::RETRY_INTERVAL + 1.second
    expect(CfdiIssueInvoiceJob.perform_now(operation.id)).to eq(:revoked)
    expect(invoice.reload).to be_status_rejected
  end

  it "no reemite si el proceso termina inesperadamente después del reclamo" do
    allow(client).to receive(:token).and_return({ "access_token" => "test-token" })
    allow(client).to receive(:issuer_id).and_return("123")
    allow(client).to receive(:issue).and_raise(RuntimeError, "fallo inesperado")
    expect { CfdiIssueInvoiceJob.perform_now(operation.id) }.to raise_error(RuntimeError)
    travel CfdiIssueOutbox::RETRY_INTERVAL + 1.second
    expect(CfdiIssueInvoiceJob.perform_now(operation.id)).to eq(:not_pending)
    expect(client).to have_received(:issue).once
    expect(invoice.reload).to be_status_processing
    expect(operation.reload).to be_status_processing
  end
end
