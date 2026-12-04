require "rails_helper"

RSpec.describe CfdiIssueInvoiceJob do
  let(:admin) { create(:user, :admin) }
  let(:invoice) { CfdiInvoice.create!(client: create(:client), created_by: admin, subtotal: 0, tax_amount: 0, total: 0) }
  let(:operation) { invoice.operations.create!(kind: :issue, attempt: 1, operation_key: SecureRandom.uuid) }

  before do
    allow(ENV).to receive(:[]).and_call_original
    %w[FACTURADOR_OUTBOX_ENABLED FACTURADOR_ISSUE_ENABLED].each do |name|
      allow(ENV).to receive(:[]).with(name).and_return("true")
    end
    allow(ENV).to receive(:[]).with("FACTURADOR_ISSUER_RFC").and_return("GOYA780416GM0")
    allow(ENV).to receive(:[]).with("FACTURADOR_ISSUER_NAME").and_return("EMPRESA DEMOSTRACION")
    allow(ENV).to receive(:[]).with("FACTURADOR_ISSUER_TAX_REGIME").and_return("612")
    allow(ENV).to receive(:[]).with("FACTURADOR_ISSUER_POSTAL_CODE").and_return("77500")
    CfdiIssueOutbox.request(operation_id: operation.id, actor: admin, lock_version: invoice.lock_version,
                            issuer: CfdiIssueOutbox.configured_issuer)
  end

  it "envía la configuración del emisor al servicio sin ponerla en los argumentos del job" do
    client = instance_double(Facturador::Client)
    allow(Facturador::Client).to receive(:from_env).and_return(client)
    expect(Facturador::IssueInvoiceService).to receive(:call).with(
      operation_id: operation.id, client: client,
      request_event_id: operation.events.find_by!(kind: "issue_requested").id,
      issuer: { "rfc" => "GOYA780416GM0", "legal_name" => "EMPRESA DEMOSTRACION",
                "tax_regime_code" => "612", "postal_code" => "77500" }
    )
    described_class.perform_now(operation.id)
  end

  it "usa el emisor confirmado aunque cambie la configuración" do
    allow(ENV).to receive(:[]).with("FACTURADOR_ISSUER_RFC").and_return(nil)
    client = instance_double(Facturador::Client)
    allow(Facturador::Client).to receive(:from_env).and_return(client)
    expect(Facturador::IssueInvoiceService).to receive(:call).with(
      operation_id: operation.id, client: client, request_event_id: anything,
      issuer: hash_including("rfc" => "GOYA780416GM0")
    )
    described_class.perform_now(operation.id)
  end

  it "informa una instantánea incompleta sin solicitar autenticación" do
    invoice.reload.update!(issuer_snapshot: {})
    expect(Facturador::Client).not_to receive(:from_env)
    expect { described_class.perform_now(operation.id) }.to raise_error(Facturador::Client::ConfigurationError)
    expect(operation.reload.error_message).to eq(I18n.t("cfdi_invoices.issue.preflight_failed"))
  end

  it "no ejecuta ni consume intentos cuando faltan banderas" do
    allow(ENV).to receive(:[]).with("FACTURADOR_ISSUE_ENABLED").and_return(nil)
    expect(Facturador::Client).not_to receive(:from_env)
    expect(described_class.perform_now(operation.id)).to eq(:disabled)
    expect(operation.events.where(kind: "issue_preflight_started")).to be_empty
  end

  it "no envía proformas sin solicitud explícita aunque llegue un job duplicado" do
    other_invoice = CfdiInvoice.create!(client: invoice.client, created_by: admin, subtotal: 0, tax_amount: 0, total: 0)
    other = other_invoice.operations.create!(kind: :issue, attempt: 1, operation_key: SecureRandom.uuid)
    expect(Facturador::Client).not_to receive(:from_env)
    expect(described_class.perform_now(other.id)).to eq(:not_requested)
  end
end
