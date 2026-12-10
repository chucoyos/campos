require "rails_helper"

RSpec.describe CfdiIssueLifecycle do
  let(:invoice) do
    CfdiInvoice.create!(client: create(:client), created_by: create(:user, :admin),
                        subtotal: 100, tax_amount: 16, total: 116)
  end
  let(:operation) { invoice.operations.create!(kind: :issue, attempt: 1, operation_key: SecureRandom.uuid) }

  it "reclama la emisión y registra el evento de forma idempotente" do
    expect(described_class.claim(operation.id)).to eq(:claimed)
    expect(described_class.claim(operation.id)).to eq(:not_pending)
    expect(invoice.reload).to be_status_processing
    expect(operation.reload).to be_status_processing
    expect(operation.started_at).to be_present
    expect(invoice.events.pluck(:kind)).to eq([ "issue_started" ])
  end

  it "mantiene bloqueado un resultado incierto sin permitir volver a reclamarlo" do
    described_class.claim(operation.id)
    expect(described_class.mark_uncertain(operation.id)).to eq(:uncertain)
    expect(described_class.mark_uncertain(operation.id)).to eq(:already_uncertain)
    expect(described_class.claim(operation.id)).to eq(:not_pending)
    expect(invoice.reload).to be_status_uncertain
    expect(operation.reload).to be_status_uncertain
    expect(invoice.events.pluck(:kind)).to eq(%w[issue_started issue_uncertain issue_verify_started])
  end

  it "rechaza intentos de marcar incierta una operación no reclamada" do
    expect { described_class.mark_uncertain(operation.id) }.to raise_error(described_class::Error)
    expect(invoice.reload).to be_status_queued
    expect(operation.reload).to be_status_pending
    expect(invoice.events).to be_empty
  end

  it "confirma una emisión y registra tareas durables de correo y documentos una sola vez" do
    described_class.claim(operation.id)
    response = { "esValido" => true, "uuid" => SecureRandom.uuid.upcase, "idComprobante" => 123,
                 "access_token" => "no-persistir" }
    expect(described_class.confirm(operation.id, response: response)).to eq(:confirmed)
    expect(described_class.confirm(operation.id, response: response)).to eq(:already_confirmed)
    expect(invoice.reload).to have_attributes(status: "issued", uuid: response["uuid"].downcase, provider_id: "123")
    expect(operation.reload).to be_status_succeeded
    expect(operation.response_snapshot).not_to have_key("access_token")
    expect(invoice.operations.where(status: "pending").pluck(:kind)).to match_array(%w[email sync_documents])
    expect(invoice.events.pluck(:kind)).to include("issue_started", "issue_succeeded", "documents_sync_requested")
  end

  it "no confirma una respuesta ambigua ni crea tareas posteriores" do
    described_class.claim(operation.id)
    expect { described_class.confirm(operation.id, response: { "esValido" => true, "uuid" => "inválido" }) }
      .to raise_error(described_class::Error)
    expect(invoice.reload).to be_status_processing
    expect(invoice.operations.count).to eq(1)
  end

  it "rechaza una operación incierta cuando el proveedor responde sin UUID" do
    described_class.claim(operation.id)
    described_class.mark_uncertain(operation.id)
    expect(described_class.reject_issue(operation.id, response: { "esValido" => false, "uuid" => nil, "errores" => [] }))
      .to eq(:rejected)
    expect(invoice.reload).to be_status_rejected
    expect(operation.reload).to be_status_failed
    expect(operation.error_message).to eq(I18n.t("cfdi_invoices.issue.provider_rejected"))
  end

  it "no acepta como rechazo una respuesta que trae UUID" do
    described_class.claim(operation.id)
    expect { described_class.reject_issue(operation.id, response: { "esValido" => false, "uuid" => SecureRandom.uuid }) }
      .to raise_error(described_class::Error)
    expect(invoice.reload).to be_status_processing
  end
end
