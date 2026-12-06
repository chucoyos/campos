require "rails_helper"

RSpec.describe CfdiIssueVerifyJob do
  let(:admin) { create(:user, :admin) }
  let(:invoice) do
    CfdiInvoice.create!(client: create(:client), created_by: admin, subtotal: 200, tax_amount: 32, total: 232,
                        status: "uncertain")
  end
  let(:operation) do
    invoice.operations.create!(kind: :issue, attempt: 1, operation_key: SecureRandom.uuid,
                               status: "uncertain", started_at: 1.minute.ago)
  end
  let(:deadline) { CfdiIssueVerifyJob::TIMEOUT.from_now.iso8601 }

  before { operation }

  it "vuelve a consultar más tarde mientras no haya coincidencia y no venza el plazo" do
    allow(Facturador::ReconcileUncertainIssueService).to receive(:auto_link!).and_return(:no_match)
    allow(Facturador::Client).to receive(:from_env).and_return(instance_double(Facturador::Client))

    expect { described_class.perform_now(operation.id, deadline) }
      .to have_enqueued_job(described_class).with(operation.id, deadline)
    expect(invoice.reload).to be_status_uncertain
  end

  it "registra el vencimiento y deja la factura para revisión manual" do
    allow(Facturador::ReconcileUncertainIssueService).to receive(:auto_link!).and_return(:no_match)
    allow(Facturador::Client).to receive(:from_env).and_return(instance_double(Facturador::Client))

    described_class.perform_now(operation.id, 1.minute.ago.iso8601)

    expect(invoice.events.where(kind: "issue_verify_timeout")).to exist
    expect(invoice.reload).to be_status_uncertain
  end

  it "termina sin reprogramar cuando la conciliación confirma el comprobante" do
    allow(Facturador::ReconcileUncertainIssueService).to receive(:auto_link!).and_return(:confirmed)
    allow(Facturador::Client).to receive(:from_env).and_return(instance_double(Facturador::Client))

    expect { described_class.perform_now(operation.id, deadline) }.not_to have_enqueued_job(described_class)
  end
end
