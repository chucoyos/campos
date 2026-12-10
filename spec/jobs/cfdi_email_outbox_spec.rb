require "rails_helper"

RSpec.describe "Despacho de correo CFDI" do
  include ActiveSupport::Testing::TimeHelpers
  include ActiveJob::TestHelper

  let(:customer) { create(:client) }
  let!(:profile) { create(:client_fiscal_profile, client: customer) }
  let(:admin) { create(:user, :admin) }
  let(:invoice) { confirmed_invoice }
  let(:operation) { invoice.operations.find_by!(kind: :email) }
  let(:client) { instance_double(Facturador::Client) }
  let(:summary) do
    { "uuid" => invoice.uuid, "idResumenComprobante" => 99, "fecha" => "2026-01-02T12:00:00",
      "total" => BigDecimal("116"), "receptorRfc" => profile.rfc, "satTipoDeComprobante" => "I" }
  end

  def confirmed_invoice
    invoice = CfdiInvoice.create!(client: customer, created_by: admin,
                                  receiver_snapshot: profile.attributes.slice("rfc", "legal_name"),
                                  subtotal: 100, tax_amount: 16, total: 116)
    issue = invoice.operations.create!(kind: :issue, attempt: 1, operation_key: SecureRandom.uuid)
    CfdiIssueLifecycle.claim(issue.id)
    CfdiIssueLifecycle.confirm(issue.id, response: { "esValido" => true, "uuid" => SecureRandom.uuid, "idComprobante" => 123 })
    invoice.reload
  end

  before do
    allow(ENV).to receive(:[]).and_call_original
    %w[FACTURADOR_EMAIL_OUTBOX_ENABLED FACTURADOR_EMAIL_ENABLED FACTURADOR_EMAIL_CONTRACT_VALIDATED].each do |name|
      allow(ENV).to receive(:[]).with(name).and_return("true")
    end
    allow(Facturador::Client).to receive(:from_env).and_return(client)
    allow(client).to receive(:ensure_email_enabled!)
    allow(client).to receive(:token).and_return({ "access_token" => "token-test" })
    allow(client).to receive(:issuer_id).and_return("123")
    allow(client).to receive(:invoice_summary) { { "resumenComprobante" => [ summary ] } }
    allow(client).to receive(:send_invoice_email).and_return({ "esValido" => true })
  end

  after do
    travel_back
    clear_enqueued_jobs
    clear_performed_jobs
  end

  it "despacha la tarea creada al confirmar emisión y la ejecuta una sola vez" do
    operation
    perform_enqueued_jobs(only: CfdiSendInvoiceEmailJob) do
      CfdiEmailOutboxDispatchJob.perform_now
    end
    expect(operation.reload).to be_status_succeeded
    expect(invoice.reload).to be_status_issued
    expect(operation.events.pluck(:kind)).to include("email_dispatch_reserved", "email_preflight_started",
                                                     "email_started", "email_succeeded")
    expect(CfdiSendInvoiceEmailJob.perform_now(operation.id)).to eq(:not_pending)
    expect(client).to have_received(:send_invoice_email).once
  end

  it "conserva la tarea y recupera un fallo de encolado después del intervalo" do
    operation
    allow(CfdiSendInvoiceEmailJob).to receive(:perform_later).and_return(false, true)
    expect { CfdiEmailOutboxDispatchJob.perform_now }.to raise_error(ActiveJob::EnqueueError)
    expect(operation.reload).to be_status_pending
    CfdiEmailOutboxDispatchJob.perform_now
    expect(CfdiSendInvoiceEmailJob).to have_received(:perform_later).once
    travel CfdiEmailOutbox::RETRY_INTERVAL + 1.second
    CfdiEmailOutboxDispatchJob.perform_now
    expect(CfdiSendInvoiceEmailJob).to have_received(:perform_later).with(operation.id).twice
  end

  it "no despacha ni consume intentos cuando falta alguna bandera" do
    operation
    expect(CfdiSendInvoiceEmailJob).not_to receive(:perform_later)
    %w[FACTURADOR_EMAIL_OUTBOX_ENABLED FACTURADOR_EMAIL_ENABLED FACTURADOR_EMAIL_CONTRACT_VALIDATED].each do |name|
      allow(ENV).to receive(:[]).with(name).and_return(nil)
      expect(CfdiEmailOutboxDispatchJob.perform_now).to eq(:disabled)
      expect(CfdiSendInvoiceEmailJob.perform_now(operation.id)).to eq(:disabled)
      allow(ENV).to receive(:[]).with(name).and_return("true")
    end
    expect(operation.events.where(kind: "email_preflight_started")).to be_empty
  end

  it "limita los fallos de autenticación a tres intentos sin alterar la emisión" do
    allow(client).to receive(:token).and_raise(Facturador::Client::NetworkError, "secreto")
    CfdiEmailOutbox::MAX_PREFLIGHT_ATTEMPTS.times do
      expect { CfdiSendInvoiceEmailJob.perform_now(operation.id) }.to raise_error(Facturador::Client::NetworkError)
      travel CfdiEmailOutbox::RETRY_INTERVAL + 1.second
    end
    expect(CfdiSendInvoiceEmailJob.perform_now(operation.id)).to eq(:not_pending)
    expect(operation.reload).to be_status_failed
    expect(operation.error_message).to eq(I18n.t("cfdi_invoices.email.preflight_exhausted"))
    expect(invoice.reload).to be_status_issued
    expect(client).to have_received(:token).exactly(3).times
    expect(client).not_to have_received(:send_invoice_email)
  end

  it "agota intentos interrumpidos antes de enviar y evita preflights simultáneos" do
    expect(CfdiEmailOutbox.begin_preflight(operation.id).first).to eq(:started)
    expect(CfdiEmailOutbox.begin_preflight(operation.id).first).to eq(:busy)
    2.times do
      travel CfdiEmailOutbox::RETRY_INTERVAL + 1.second
      expect(CfdiEmailOutbox.begin_preflight(operation.id).first).to eq(:started)
    end
    travel CfdiEmailOutbox::RETRY_INTERVAL + 1.second
    expect(CfdiEmailOutbox.begin_preflight(operation.id).first).to eq(:exhausted)
    expect(operation.reload).to be_status_failed
    expect(client).not_to have_received(:send_invoice_email)
  end

  it "ignora un fallo de preflight de un intento ya sustituido" do
    _, first_id = CfdiEmailOutbox.begin_preflight(operation.id)
    travel CfdiEmailOutbox::RETRY_INTERVAL + 1.second
    expect(CfdiEmailOutbox.begin_preflight(operation.id).first).to eq(:started)
    expect(CfdiEmailOutbox.record_preflight_failure(operation.id, first_id)).to eq(:superseded)
    expect(operation.reload).to be_status_pending
    expect(operation.error_message).to be_nil
  end

  it "no reenvía tras un timeout ni después de una interrupción durante el POST" do
    allow(client).to receive(:send_invoice_email).and_raise(Facturador::Client::NetworkError)
    expect { CfdiSendInvoiceEmailJob.perform_now(operation.id) }.to raise_error(Facturador::Client::NetworkError)
    expect(operation.reload).to be_status_uncertain
    travel CfdiEmailOutbox::RETRY_INTERVAL + 1.second
    expect(CfdiSendInvoiceEmailJob.perform_now(operation.id)).to eq(:not_pending)
    expect(client).to have_received(:send_invoice_email).once

    other = confirmed_invoice
    other_operation = other.operations.find_by!(kind: :email)
    allow(client).to receive(:invoice_summary).and_return({ "resumenComprobante" => [ summary.merge("uuid" => other.uuid) ] })
    allow(client).to receive(:send_invoice_email).and_raise(RuntimeError, "interrupción")
    expect { CfdiSendInvoiceEmailJob.perform_now(other_operation.id) }.to raise_error(RuntimeError)
    expect(other_operation.reload).to be_status_processing
    travel CfdiEmailOutbox::RETRY_INTERVAL + 1.second
    expect(CfdiSendInvoiceEmailJob.perform_now(other_operation.id)).to eq(:not_pending)
    expect(client).to have_received(:send_invoice_email).twice
  end

  it "envía un correo automático al confirmar la cancelación sin revertir el CFDI si falla" do
    allow(ENV).to receive(:[]).with("FACTURADOR_CANCEL_OUTBOX_ENABLED").and_return("true")
    allow(ENV).to receive(:[]).with("FACTURADOR_CANCEL_ENABLED").and_return("true")
    CfdiSendInvoiceEmailJob.perform_now(operation.id)
    cancel_operation = CfdiCancelOutbox.request(
      invoice_id: invoice.id, actor: admin, lock_version: invoice.lock_version, motive: "02"
    )
    CfdiCancelLifecycle.claim(cancel_operation.id)
    allow(CfdiEmailOutbox).to receive(:enqueue_now).and_return(true)
    CfdiCancelLifecycle.confirm(
      cancel_operation.id,
      response: { "esValido" => true, "uuid" => invoice.uuid, "subEstatusId" => 3,
                  "descripcion" => "Cancelado (Directo)" }
    )
    cancellation_email = invoice.operations.where(kind: :email).order(:attempt).last
    allow(client).to receive(:send_invoice_email).and_raise(Facturador::Client::NetworkError)

    expect { CfdiSendInvoiceEmailJob.perform_now(cancellation_email.id) }
      .to raise_error(Facturador::Client::NetworkError)
    expect(invoice.reload).to be_status_cancelled
    expect(cancellation_email.reload).to be_status_uncertain
    expect(client).to have_received(:send_invoice_email).twice
  end

  it "serializa el correo de cancelación detrás de otro correo activo" do
    allow(ENV).to receive(:[]).with("FACTURADOR_CANCEL_OUTBOX_ENABLED").and_return("true")
    allow(ENV).to receive(:[]).with("FACTURADOR_CANCEL_ENABLED").and_return("true")
    cancel_operation = CfdiCancelOutbox.request(
      invoice_id: invoice.id, actor: admin, lock_version: invoice.lock_version, motive: "02"
    )
    CfdiCancelLifecycle.claim(cancel_operation.id)
    allow(CfdiEmailOutbox).to receive(:enqueue_now).and_return(false)
    CfdiCancelLifecycle.confirm(
      cancel_operation.id,
      response: { "esValido" => true, "uuid" => invoice.uuid, "subEstatusId" => 3,
                  "descripcion" => "Cancelado (Directo)" }
    )
    cancellation_email = invoice.operations.where(kind: :email).order(:attempt).last

    expect(CfdiEmailOutbox.begin_preflight(cancellation_email.id).first).to eq(:not_pending)
    operation.claim!
    operation.succeed!
    expect(CfdiEmailOutbox.begin_preflight(cancellation_email.id).first).to eq(:started)
  end

  it "registra el destinatario inválido sin reintentar ni afectar la factura" do
    operation
    profile.update_column(:email, "inválido")
    expect(CfdiSendInvoiceEmailJob.perform_now(operation.id)).to eq(:invalid_recipient)
    expect(operation.reload).to be_status_failed
    expect(invoice.reload).to be_status_issued
    expect(client).not_to have_received(:token)
  end

  it "despacha un reintento autorizado y envía al correo fiscal corregido" do
    operation
    profile.update_column(:email, "inválido")
    expect(CfdiSendInvoiceEmailJob.perform_now(operation.id)).to eq(:invalid_recipient)
    profile.update!(email: "corregido@example.com")
    retry_operation = CfdiEmailRetry.call(invoice_id: invoice.id, operation_id: operation.id, actor: admin)
    perform_enqueued_jobs(only: CfdiSendInvoiceEmailJob) do
      CfdiEmailOutboxDispatchJob.perform_now
    end

    expect(retry_operation.reload).to be_status_succeeded
    expect(client).to have_received(:send_invoice_email).with(
      access_token: "token-test", issuer_id: "123", payload: hash_including("para" => "corregido@example.com")
    ).once
    expect(invoice.reload).to be_status_issued
  end

  it "bloquea un reintento si el solicitante pierde su rol durante la consulta previa" do
    operation
    profile.update_column(:email, "inválido")
    CfdiSendInvoiceEmailJob.perform_now(operation.id)
    profile.update!(email: "corregido@example.com")
    retry_operation = CfdiEmailRetry.call(invoice_id: invoice.id, operation_id: operation.id, actor: admin)
    allow(client).to receive(:token) do
      admin.update!(role: "grua")
      { "access_token" => "token-test" }
    end
    expect { CfdiSendInvoiceEmailJob.perform_now(retry_operation.id) }.to raise_error(CfdiEmailLifecycle::RequesterRevoked)
    expect(retry_operation.reload.error_message).to eq(I18n.t("cfdi_invoices.email.requester_revoked"))
    expect(retry_operation.events.where(kind: "email_outbox_blocked")).to exist
    expect(client).not_to have_received(:send_invoice_email)
  end

  it "bloquea el reintento si falla la consulta después de revocar al solicitante" do
    operation
    profile.update_column(:email, "inválido")
    CfdiSendInvoiceEmailJob.perform_now(operation.id)
    profile.update!(email: "corregido@example.com")
    retry_operation = CfdiEmailRetry.call(invoice_id: invoice.id, operation_id: operation.id, actor: admin)
    allow(client).to receive(:token) do
      admin.update!(role: "grua")
      raise Facturador::Client::NetworkError
    end
    expect { CfdiSendInvoiceEmailJob.perform_now(retry_operation.id) }.to raise_error(CfdiEmailLifecycle::RequesterRevoked)
    expect(retry_operation.reload.error_message).to eq(I18n.t("cfdi_invoices.email.requester_revoked"))
    expect(retry_operation.events.where(kind: "email_outbox_blocked")).to exist
  end

  it "bloquea un registro inconsistente y continúa con otras tareas" do
    operation.update!(request_snapshot: {})
    other = confirmed_invoice.operations.find_by!(kind: :email)
    allow(CfdiSendInvoiceEmailJob).to receive(:perform_later).and_return(true)
    CfdiEmailOutboxDispatchJob.perform_now
    expect(CfdiSendInvoiceEmailJob).to have_received(:perform_later).with(other.id).once
    expect(operation.events.where(kind: "email_outbox_blocked").count).to eq(1)
    expect(operation.reload.error_message).to eq(I18n.t("cfdi_invoices.email.inconsistent_operation"))
    operation.update!(request_snapshot: nil)
    expect(CfdiSendInvoiceEmailJob.perform_now(operation.id)).to eq(:not_pending)
    expect(CfdiEmailLifecycle.check_recipient(operation.id)).to eq(:not_pending)
  end

  it "no envía si falta la confirmación de emisión verificable" do
    operation
    invoice.operations.find_by!(kind: :issue).update!(response_snapshot: {})
    expect { CfdiSendInvoiceEmailJob.perform_now(operation.id) }.to raise_error(CfdiEmailLifecycle::Error)
    expect(operation.events.where(kind: "email_outbox_blocked").count).to eq(1)
    expect(client).not_to have_received(:send_invoice_email)
  end
end
