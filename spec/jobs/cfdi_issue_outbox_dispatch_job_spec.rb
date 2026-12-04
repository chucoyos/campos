require "rails_helper"

RSpec.describe CfdiIssueOutboxDispatchJob do
  include ActiveSupport::Testing::TimeHelpers

  let(:admin) { create(:user, :admin) }
  let(:invoice) { CfdiInvoice.create!(client: create(:client), created_by: admin, subtotal: 0, tax_amount: 0, total: 0) }
  let(:operation) { invoice.operations.create!(kind: :issue, attempt: 1, operation_key: SecureRandom.uuid) }
  let(:issuer) { { "rfc" => "TEST", "legal_name" => "Emisor", "tax_regime_code" => "612", "postal_code" => "77500" } }

  after { travel_back }

  before do
    allow(ENV).to receive(:[]).and_call_original
    %w[FACTURADOR_OUTBOX_ENABLED FACTURADOR_ISSUE_ENABLED].each do |name|
      allow(ENV).to receive(:[]).with(name).and_return("true")
    end
    allow(ENV).to receive(:[]).with("FACTURADOR_FISCAL_VALIDATED").and_return(nil)
    allow(CfdiIssueOutbox).to receive(:configured_issuer).and_return(issuer)
  end

  def request_issue(issue)
    CfdiIssueOutbox.request(operation_id: issue.id, actor: admin, lock_version: issue.cfdi_invoice.reload.lock_version,
                            issuer: issuer)
  end

  it "solo despacha intenciones explícitas, no proformas guardadas" do
    operation
    expect(CfdiIssueInvoiceJob).not_to receive(:perform_later)
    described_class.perform_now
  end

  it "recupera un despacho perdido sin encolar nuevamente durante el intervalo" do
    request_issue(operation)
    expect(CfdiIssueOutbox.reserve_dispatch(operation.id)).to eq(:reserved)
    allow(CfdiIssueInvoiceJob).to receive(:perform_later).and_return(true)
    described_class.perform_now
    expect(CfdiIssueInvoiceJob).not_to have_received(:perform_later)
    travel CfdiIssueOutbox::RETRY_INTERVAL + 1.second do
      described_class.perform_now
      expect(CfdiIssueInvoiceJob).to have_received(:perform_later).with(operation.id).once
    end
  end

  it "expone el fallo de encolado y conserva la intención para recuperarla" do
    request_issue(operation)
    allow(CfdiIssueInvoiceJob).to receive(:perform_later).and_return(false, true)
    expect { described_class.perform_now }.to raise_error(ActiveJob::EnqueueError)
    expect(operation.reload).to be_status_pending
    travel CfdiIssueOutbox::RETRY_INTERVAL + 1.second do
      described_class.perform_now
      expect(CfdiIssueInvoiceJob).to have_received(:perform_later).twice
    end
  end

  it "no despacha si falta cualquiera de las banderas" do
    request_issue(operation)
    expect(CfdiIssueInvoiceJob).not_to receive(:perform_later)
    %w[FACTURADOR_OUTBOX_ENABLED FACTURADOR_ISSUE_ENABLED].each do |name|
      allow(ENV).to receive(:[]).with(name).and_return(nil)
      expect(described_class.perform_now).to eq(:disabled)
      allow(ENV).to receive(:[]).with(name).and_return("true")
    end
    expect(operation.events.where(kind: "issue_dispatch_reserved")).to be_empty
  end

  it "aísla una operación inconsistente sin impedir el despacho de otras" do
    request_issue(operation)
    operation.update!(request_snapshot: { "version" => "4.0" })
    other_invoice = CfdiInvoice.create!(client: invoice.client, created_by: admin, subtotal: 0, tax_amount: 0, total: 0)
    other = other_invoice.operations.create!(kind: :issue, attempt: 1, operation_key: SecureRandom.uuid)
    request_issue(other)
    allow(CfdiIssueInvoiceJob).to receive(:perform_later).and_return(true)

    described_class.perform_now
    expect(CfdiIssueInvoiceJob).to have_received(:perform_later).with(other.id).once
    expect(operation.events.where(kind: "issue_outbox_blocked").count).to eq(1)
    expect(operation.reload.error_message).to eq(I18n.t("cfdi_invoices.issue.inconsistent_pending"))
    operation.update!(request_snapshot: nil)
    expect(CfdiIssueOutbox.begin_preflight(operation.id)).to eq([ :blocked, nil, nil ])
    travel CfdiIssueOutbox::RETRY_INTERVAL + 1.second do
      described_class.perform_now
      expect(CfdiIssueInvoiceJob).not_to have_received(:perform_later).with(operation.id)
    end
  end
end
