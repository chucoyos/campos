require "rails_helper"

RSpec.describe CfdiIssueOutbox do
  include ActiveSupport::Testing::TimeHelpers

  let(:admin) { create(:user, :admin) }
  let(:invoice) { CfdiInvoice.create!(client: create(:client), created_by: admin, subtotal: 0, tax_amount: 0, total: 0) }
  let(:operation) { invoice.operations.create!(kind: :issue, attempt: 1, operation_key: SecureRandom.uuid) }
  let(:issuer) { { "rfc" => "TEST", "legal_name" => "Emisor", "tax_regime_code" => "612", "postal_code" => "77500" } }

  before do
    allow(described_class).to receive(:enabled?).and_return(true)
    allow(described_class).to receive(:configured_issuer).and_return(issuer)
  end

  after { travel_back }

  def request_issue
    described_class.request(operation_id: operation.id, actor: admin, lock_version: invoice.lock_version, issuer: issuer)
  end

  it "requiere solicitud administrativa explícita y registra una sola intención" do
    expect(described_class.begin_preflight(operation.id)).to eq([ :not_requested, nil, nil ])
    expect(described_class.reserve_dispatch(operation.id)).to eq(:not_requested)
    expect {
      described_class.request(operation_id: operation.id, actor: create(:user, :cliente, client: invoice.client),
                              lock_version: invoice.lock_version, issuer: issuer)
    }.to raise_error(described_class::Error)
    expect(request_issue).to eq(:requested)
    expect(request_issue).to eq(:already_requested)
    expect(operation.events.where(kind: "issue_requested").count).to eq(1)
  end

  it "rechaza una operación pendiente que conserva evidencia de envío" do
    operation.update!(request_snapshot: { "version" => "4.0" })
    expect { request_issue }.to raise_error(described_class::Error, I18n.t("cfdi_invoices.issue.inconsistent_pending"))
    expect(operation.events).to be_empty
  end

  it "rechaza la solicitud deshabilitada, una versión obsoleta o un emisor diferente" do
    allow(described_class).to receive(:enabled?).and_return(false)
    expect { request_issue }.to raise_error(described_class::Error, I18n.t("cfdi_invoices.provider.issue_disabled"))
    allow(described_class).to receive(:enabled?).and_return(true)
    version = invoice.lock_version
    invoice.touch
    expect {
      described_class.request(operation_id: operation.id, actor: admin, lock_version: version, issuer: issuer)
    }.to raise_error(described_class::Error, I18n.t("cfdi_invoices.preparation.stale"))
    expect {
      described_class.request(operation_id: operation.id, actor: admin, lock_version: invoice.lock_version,
                              issuer: issuer.merge("rfc" => "OTRO"))
    }.to raise_error(described_class::Error, I18n.t("cfdi_invoices.issue.issuer_changed"))
    expect(operation.events).to be_empty
    expect(invoice.reload.issuer_snapshot).to be_empty
  end

  it "bloquea un emisor incompleto antes de registrar la solicitud" do
    issuer["postal_code"] = ""
    expect { request_issue }.to raise_error(described_class::Error, I18n.t("cfdi_invoices.provider.missing_issuer"))
    expect(operation.events).to be_empty
  end

  it "limita reservas de despacho y permite recuperarlas si se perdió el job" do
    request_issue
    expect(described_class.reserve_dispatch(operation.id)).to eq(:reserved)
    expect(described_class.reserve_dispatch(operation.id)).to eq(:recent)
    travel CfdiIssueOutbox::RETRY_INTERVAL + 1.second do
      expect(described_class.reserve_dispatch(operation.id)).to eq(:reserved)
    end
  end

  it "limita el preflight y falla explícitamente tras tres intentos interrumpidos" do
    request_issue
    described_class::MAX_PREFLIGHT_ATTEMPTS.times do
      state, attempt_id = described_class.begin_preflight(operation.id)
      expect(state).to eq(:started)
      expect(attempt_id).to be_present
      expect(described_class.begin_preflight(operation.id)).to eq([ :busy, nil, nil ])
      travel described_class::RETRY_INTERVAL + 1.second
    end
    expect(described_class.begin_preflight(operation.id)).to eq([ :exhausted, nil, nil ])
    expect(invoice.reload).to be_status_rejected
    expect(operation.reload).to be_status_failed
    expect(operation.error_message).to eq(I18n.t("cfdi_invoices.issue.preflight_exhausted"))
    expect(described_class.begin_preflight(operation.id)).to eq([ :not_pending, nil, nil ])
  end

  it "ignora errores tardíos de un intento reemplazado" do
    request_issue
    _, first = described_class.begin_preflight(operation.id)
    travel described_class::RETRY_INTERVAL + 1.second
    _, second = described_class.begin_preflight(operation.id)
    expect(described_class.record_preflight_failure(operation.id, first)).to eq(:superseded)
    expect(described_class.record_preflight_failure(operation.id, second)).to eq(:failed)
    expect(operation.reload).to be_status_pending
    expect(operation.events.where(kind: "issue_preflight_failed").count).to eq(1)
  end

  it "bloquea la solicitud si su autor perdió el permiso antes del preflight" do
    request_issue
    admin.update!(role: "grua")
    expect(described_class.begin_preflight(operation.id)).to eq([ :revoked, nil, nil ])
    expect(invoice.reload).to be_status_rejected
    expect(operation.reload.error_message).to eq(I18n.t("cfdi_invoices.issue.requester_revoked"))
    expect(operation.events.where(kind: "issue_preflight_started")).to be_empty
  end

  it "nunca vuelve a reservar ni reintentar después del reclamo" do
    request_issue
    _, attempt_id = described_class.begin_preflight(operation.id)
    expect(CfdiIssueLifecycle.claim(operation.id)).to eq(:claimed)
    expect(described_class.record_preflight_failure(operation.id, attempt_id)).to eq(:not_pending)
    expect(described_class.reserve_dispatch(operation.id)).to eq(:not_pending)
    expect(described_class.begin_preflight(operation.id)).to eq([ :not_pending, nil, nil ])
    expect(invoice.reload).to be_status_processing
  end

  context "cuando la emisión fue rechazada por el proveedor" do
    let(:rejected_response) { { "esValido" => false, "uuid" => nil, "estatus" => "Pendiente" } }

    before do
      invoice.update_columns(status: "rejected", lock_version: 3)
      operation.update!(status: :failed, attempt: 1, response_snapshot: rejected_response,
                        request_snapshot: { "version" => "4.0" }, error_message: "rechazado")
    end

    def retry_issue_request(lock_version: 3, actor: admin, issuer: self.issuer)
      described_class.retry_rejected(invoice_id: invoice.id, actor: actor, lock_version: lock_version, issuer: issuer)
    end

    it "crea un nuevo intento solicitado y devuelve la factura a la cola" do
      expect(retry_issue_request).to eq(:requested)
      retry_op = invoice.operations.where(kind: :issue).order(:attempt).last
      expect(retry_op.attempt).to eq(2)
      expect(retry_op.events.exists?(kind: "issue_requested")).to be(true)
      expect(invoice.reload).to be_status_queued
    end

    it "rechaza reintentar sin ser administrador" do
      expect { retry_issue_request(actor: create(:user, :cliente, client: invoice.client)) }
        .to raise_error(described_class::Error, I18n.t("cfdi_invoices.preparation.unauthorized"))
      expect(invoice.operations.count).to eq(1)
    end

    it "rechaza reintentar si la factura no está rechazada" do
      invoice.update_columns(status: "uncertain")
      expect { retry_issue_request }.to raise_error(described_class::Error, I18n.t("cfdi_invoices.issue.not_rejected"))
    end

    it "permite reintentar cuando la falla ocurrió antes de enviar la petición al proveedor" do
      operation.update!(response_snapshot: {}, error_message: I18n.t("cfdi_invoices.provider.invalid_payload"))
      invoice.events.create!(cfdi_invoice_operation: operation, kind: "issue_preflight_failed")
      expect(retry_issue_request).to eq(:requested)
      expect(invoice.operations.where(kind: :issue).count).to eq(2)
    end

    it "rechaza reintentar cuando la falla no fue un rechazo del proveedor" do
      operation.update!(response_snapshot: { "esValido" => true, "uuid" => "abc" })
      expect { retry_issue_request }.to raise_error(described_class::Error, I18n.t("cfdi_invoices.issue.retry_not_failed"))
      expect(invoice.operations.count).to eq(1)
    end

    it "rechaza reintentar con una versión obsoleta" do
      expect { retry_issue_request(lock_version: 2) }.to raise_error(described_class::Error, I18n.t("cfdi_invoices.issue.retry_stale"))
      expect(invoice.operations.count).to eq(1)
    end
  end
end
