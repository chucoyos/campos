require "rails_helper"

RSpec.describe CfdiEmailRetry do
  include ActiveSupport::Testing::TimeHelpers

  let(:admin) { create(:user, :admin) }
  let(:customer) { create(:client) }
  let!(:profile) { create(:client_fiscal_profile, client: customer) }
  let(:invoice) do
    record = CfdiInvoice.create!(client: customer, created_by: admin,
                                 receiver_snapshot: profile.attributes.slice("rfc", "legal_name"),
                                 subtotal: 100, tax_amount: 16, total: 116)
    issue = record.operations.create!(kind: :issue, attempt: 1, operation_key: SecureRandom.uuid)
    CfdiIssueLifecycle.claim(issue.id)
    CfdiIssueLifecycle.confirm(issue.id, response: { "esValido" => true, "uuid" => SecureRandom.uuid, "idComprobante" => 123 })
    record.reload
  end
  let(:previous) { invoice.operations.find_by!(kind: :email) }

  def request_retry(actor: admin, operation_id: previous.id)
    described_class.call(invoice_id: invoice.id, operation_id: operation_id, actor: actor)
  end

  def fail_recipient
    previous
    profile.update_column(:email, "no-es-email")
    expect(CfdiEmailLifecycle.check_recipient(previous.id)).to eq(:invalid_recipient)
  end

  it "registra el reintento durable, el solicitante y el intento anterior sin duplicar solicitudes" do
    fail_recipient
    profile.update!(email: "corregido@example.com")
    operation = request_retry
    expect(operation).to have_attributes(kind: "email", status: "pending", attempt: 2)
    expect(previous.reload).to be_status_failed
    event = operation.events.find_by!(kind: "email_retry_requested")
    expect(event.actor).to eq(admin)
    expect(event.details).to eq("previous_operation_id" => previous.id)
    expect(invoice.reload).to be_status_issued
    expect { request_retry }.to raise_error(described_class::Error)
    expect(invoice.operations.where(kind: :email).count).to eq(2)
    expect(CfdiEmailOutbox.begin_preflight(operation.id).first).to eq(:started)
  end

  it "permite reintentar si se agotó la consulta previa sin enviar" do
    3.times do
      _, attempt_id = CfdiEmailOutbox.begin_preflight(previous.id)
      CfdiEmailOutbox.record_preflight_failure(previous.id, attempt_id)
      travel 2.minutes + 1.second
    end
    expect(previous.reload).to be_status_failed
    expect(request_retry).to be_status_pending
  ensure
    travel_back
  end

  it "permite reintentar cuando consta que se deshabilitó antes del POST" do
    summary = { "uuid" => invoice.uuid, "idResumenComprobante" => 99, "fecha" => "2026-01-02T12:00:00",
                "total" => BigDecimal("116"), "receptorRfc" => profile.rfc, "satTipoDeComprobante" => "I" }
    CfdiEmailLifecycle.claim(previous.id, summary: summary)
    CfdiEmailLifecycle.reject_disabled(previous.id)
    expect(request_retry).to be_status_pending
  end

  it "rechaza operaciones pendientes, en proceso e inciertas" do
    expect { request_retry }.to raise_error(described_class::Error)
    previous.claim!
    expect { request_retry }.to raise_error(described_class::Error)
    previous.mark_uncertain!
    expect { request_retry }.to raise_error(described_class::Error)

    expect(invoice.operations.where(kind: :email).count).to eq(1)
  end

  it "rechaza fallos sin evidencia de que no hubo POST" do
    previous.claim!
    previous.fail!
    previous.update!(finished_at: Time.current)
    expect { request_retry }.to raise_error(described_class::Error)
  end

  it "rechaza envíos aceptados por el proveedor" do
    previous.claim!
    previous.succeed!
    expect { request_retry }.to raise_error(described_class::Error)
  end

  it "no confía en un fallo preflight si hay evidencia anterior de resultado incierto" do
    fail_recipient
    invoice.events.create!(cfdi_invoice_operation: previous, kind: "email_uncertain")
    expect { request_retry }.to raise_error(described_class::Error)
  end

  it "rechaza datos contradictorios que indiquen un reclamo previo" do
    fail_recipient
    invoice.events.create!(cfdi_invoice_operation: previous, kind: "email_started")
    expect { request_retry }.to raise_error(described_class::Error)
  end

  it "rechaza actores no administradores, solicitudes malformadas y confirmaciones inconsistentes" do
    fail_recipient
    expect { request_retry(actor: create(:user, :grua)) }.to raise_error(described_class::Error)
    expect { request_retry(operation_id: "#{previous.id}invalido") }.to raise_error(described_class::Error)
    invoice.operations.find_by!(kind: :issue).update!(response_snapshot: {})
    expect { request_retry }.to raise_error(described_class::Error)
    expect(invoice.operations.where(kind: :email).count).to eq(1)
  end

  it "bloquea el reintento si se revoca al solicitante antes del despacho" do
    fail_recipient
    operation = request_retry
    admin.update!(role: "grua")
    expect { CfdiEmailOutbox.reserve_dispatch(operation.id) }.to raise_error(CfdiEmailLifecycle::RequesterRevoked)
    allow(ENV).to receive(:[]).and_call_original
    %w[FACTURADOR_EMAIL_OUTBOX_ENABLED FACTURADOR_EMAIL_ENABLED FACTURADOR_EMAIL_CONTRACT_VALIDATED].each do |name|
      allow(ENV).to receive(:[]).with(name).and_return("true")
    end
    CfdiEmailOutboxDispatchJob.perform_now
    expect(operation.reload.error_message).to eq(I18n.t("cfdi_invoices.email.requester_revoked"))
    expect(operation.events.where(kind: "email_outbox_blocked")).to exist
  end

  it "revalida el rol antes del reclamo, incluso después de iniciar el preflight" do
    fail_recipient
    profile.update!(email: "corregido@example.com")
    operation = request_retry
    expect(CfdiEmailOutbox.begin_preflight(operation.id).first).to eq(:started)
    admin.update!(role: "grua")
    expect { CfdiEmailLifecycle.claim(operation.id, summary: {}) }.to raise_error(CfdiEmailLifecycle::RequesterRevoked)
    expect(operation.reload).to be_status_pending
  end
end
