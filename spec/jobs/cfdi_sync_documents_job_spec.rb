require "rails_helper"

RSpec.describe "Sincronización automática de documentos CFDI" do
  include ActiveSupport::Testing::TimeHelpers
  include ActiveJob::TestHelper

  let(:invoice) do
    CfdiInvoice.create!(
      client: create(:client), created_by: create(:user, :admin),
      issuer_snapshot: { "rfc" => "GOYA780416GM0" },
      receiver_snapshot: { "rfc" => "EKU9003173C9" },
      subtotal: 100, tax_amount: 16, total: 116
    )
  end
  let(:issue) { invoice.operations.create!(kind: :issue, attempt: 1, operation_key: SecureRandom.uuid) }
  let(:client) { instance_double(Facturador::Client) }

  def confirm_invoice
    CfdiIssueLifecycle.claim(issue.id)
    CfdiIssueLifecycle.confirm(issue.id, response: { "esValido" => true, "uuid" => SecureRandom.uuid, "idComprobante" => 123 })
    invoice.reload.operations.find_by!(kind: :sync_documents)
  end

  before do
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with("FACTURADOR_DOCUMENT_SYNC_ENABLED").and_return("true")
    allow(Facturador::Client).to receive(:from_env).and_return(client)
  end

  after do
    travel_back
    clear_enqueued_jobs
    clear_performed_jobs
  end

  it "encola al confirmar y guarda XML y PDF una sola vez" do
    operation = nil
    expect { operation = confirm_invoice }.to have_enqueued_job(CfdiSyncDocumentsJob)
    uuid = invoice.reload.uuid
    xml = <<~XML
      <cfdi:Comprobante xmlns:cfdi="http://www.sat.gob.mx/cfd/4" xmlns:tfd="http://www.sat.gob.mx/TimbreFiscalDigital" Version="4.0" Moneda="MXN" Total="116.00">
        <cfdi:Emisor Rfc="GOYA780416GM0"/><cfdi:Receptor Rfc="EKU9003173C9"/>
        <cfdi:Complemento><tfd:TimbreFiscalDigital UUID="#{uuid.upcase}"/></cfdi:Complemento>
      </cfdi:Comprobante>
    XML
    allow(client).to receive(:token).and_return("access_token" => "token")
    allow(client).to receive(:issuer_id).and_return("123")
    allow(client).to receive(:download_xml).and_return(xml)
    allow(client).to receive(:generate_pdf)
    allow(client).to receive(:pdf_url).and_return("https://files.example.test/doc.pdf")
    allow(client).to receive(:download_pdf).and_return("%PDF-1.7\n%%EOF")

    expect(CfdiSyncDocumentsJob.perform_now(operation.id)).to eq(:synced)
    expect(invoice.reload.xml_file).to be_attached
    expect(invoice.pdf_file).to be_attached
    expect(operation.reload).to be_status_succeeded
    expect(CfdiSyncDocumentsJob.perform_now(operation.id)).to eq(:not_pending)
    expect(client).to have_received(:download_xml).once
    expect(client).to have_received(:generate_pdf).once
  end

  it "recupera un fallo de encolado sin afectar la emisión" do
    allow(CfdiSyncDocumentsJob).to receive(:perform_later).and_return(false, true)
    operation = confirm_invoice
    expect(invoice.reload).to be_status_issued
    expect(operation).to be_status_pending
    travel CfdiDocumentsOutbox::RETRY_INTERVAL + 1.second
    CfdiDocumentsOutboxDispatchJob.perform_now
    expect(CfdiSyncDocumentsJob).to have_received(:perform_later).with(operation.id).twice
  end

  it "no encola otra tarea al confirmar dos veces la misma emisión" do
    operation = confirm_invoice
    clear_enqueued_jobs
    expect {
      CfdiIssueLifecycle.confirm(issue.id, response: {
        "esValido" => true, "uuid" => invoice.uuid, "idComprobante" => 123
      })
    }.not_to have_enqueued_job(CfdiSyncDocumentsJob)
    expect(invoice.operations.where(kind: :sync_documents)).to contain_exactly(operation)
  end

  it "encola documentos al confirmar una emisión previamente incierta" do
    CfdiIssueLifecycle.claim(issue.id)
    CfdiIssueLifecycle.mark_uncertain(issue.id)
    expect {
      CfdiIssueLifecycle.confirm(issue.id, response: {
        "esValido" => true, "uuid" => SecureRandom.uuid, "idComprobante" => 123
      })
    }.to have_enqueued_job(CfdiSyncDocumentsJob)
    expect(invoice.reload).to be_status_issued
  end

  it "conserva el XML y vuelve a intentar el PDF si la primera descarga falla" do
    operation = confirm_invoice
    xml = <<~XML
      <cfdi:Comprobante xmlns:cfdi="http://www.sat.gob.mx/cfd/4" xmlns:tfd="http://www.sat.gob.mx/TimbreFiscalDigital" Version="4.0" Moneda="MXN" Total="116.00">
        <cfdi:Emisor Rfc="GOYA780416GM0"/><cfdi:Receptor Rfc="EKU9003173C9"/>
        <cfdi:Complemento><tfd:TimbreFiscalDigital UUID="#{invoice.reload.uuid.upcase}"/></cfdi:Complemento>
      </cfdi:Comprobante>
    XML
    allow(client).to receive(:token).and_return("access_token" => "token")
    allow(client).to receive(:issuer_id).and_return("123")
    allow(client).to receive(:download_xml).and_return(xml)
    allow(client).to receive(:generate_pdf).and_raise(Facturador::Client::NetworkError).once
    allow(client).to receive(:pdf_url).and_return("https://files.example.test/doc.pdf")
    allow(client).to receive(:download_pdf).and_return("%PDF-1.7\n%%EOF")

    expect { CfdiSyncDocumentsJob.perform_now(operation.id) }.to raise_error(Facturador::Client::NetworkError)
    expect(invoice.reload.xml_file).to be_attached
    expect(invoice.pdf_file).not_to be_attached
    allow(client).to receive(:generate_pdf)
    travel CfdiDocumentsOutbox::RETRY_INTERVAL + 1.second
    expect(CfdiSyncDocumentsJob.perform_now(operation.id)).to eq(:synced)
    expect(invoice.reload.pdf_file).to be_attached
    expect(client).to have_received(:download_xml).once
  end

  it "reintenta errores sin repetir la emisión y agota los intentos" do
    operation = confirm_invoice
    allow(Facturador::InvoiceDocumentSync).to receive(:call).and_raise(Facturador::Client::NetworkError, "fallo")
    CfdiDocumentsOutbox::MAX_ATTEMPTS.times do
      expect { CfdiSyncDocumentsJob.perform_now(operation.id) }.to raise_error(Facturador::Client::NetworkError)
      travel CfdiDocumentsOutbox::RETRY_INTERVAL + 1.second
    end
    expect(CfdiSyncDocumentsJob.perform_now(operation.id)).to eq(:exhausted)
    expect(operation.reload).to be_status_failed
    expect(invoice.reload).to be_status_issued
    expect(Facturador::InvoiceDocumentSync).to have_received(:call).exactly(3).times
  end

  it "no ejecuta duplicados simultáneos y recupera un intento interrumpido" do
    operation = confirm_invoice
    state, = CfdiDocumentsOutbox.begin_attempt(operation.id)
    expect(state).to eq(:started)
    expect(CfdiSyncDocumentsJob.perform_now(operation.id)).to eq(:busy)
    travel CfdiDocumentsOutbox::LEASE_DURATION + 1.second
    allow(Facturador::InvoiceDocumentSync).to receive(:call).and_return({ xml: :synced, pdf: :synced })
    expect(CfdiSyncDocumentsJob.perform_now(operation.id)).to eq(:synced)
  end

  it "omite intentos activos en el despachador y los recupera al vencer la reserva" do
    operation = confirm_invoice
    CfdiDocumentsOutbox.begin_attempt(operation.id)
    clear_enqueued_jobs
    travel CfdiDocumentsOutbox::RETRY_INTERVAL + 1.second
    expect { CfdiDocumentsOutboxDispatchJob.perform_now }.not_to have_enqueued_job(CfdiSyncDocumentsJob)
    travel CfdiDocumentsOutbox::LEASE_DURATION
    expect { CfdiDocumentsOutboxDispatchJob.perform_now }
      .to have_enqueued_job(CfdiSyncDocumentsJob).with(operation.id)
  end

  it "no procesa tareas anteriores ni consume intentos con la bandera apagada" do
    operation = confirm_invoice
    operation.events.where(kind: "documents_sync_requested").delete_all
    expect(CfdiSyncDocumentsJob.perform_now(operation.id)).to eq(:not_pending)
    allow(ENV).to receive(:[]).with("FACTURADOR_DOCUMENT_SYNC_ENABLED").and_return(nil)
    expect(CfdiSyncDocumentsJob.perform_now(operation.id)).to eq(:disabled)
    expect(operation.events.where(kind: "documents_sync_started")).to be_empty
  end

  it "conserva la solicitud si la sincronización está deshabilitada al emitir" do
    allow(ENV).to receive(:[]).with("FACTURADOR_DOCUMENT_SYNC_ENABLED").and_return(nil)
    operation = nil
    expect { operation = confirm_invoice }.not_to have_enqueued_job(CfdiSyncDocumentsJob)
    expect(operation.events.where(kind: "documents_sync_requested")).to exist
    allow(ENV).to receive(:[]).with("FACTURADOR_DOCUMENT_SYNC_ENABLED").and_return("true")
    expect { CfdiDocumentsOutboxDispatchJob.perform_now }
      .to have_enqueued_job(CfdiSyncDocumentsJob).with(operation.id)
  end

  it "avisa del avance sin incluir información fiscal en el canal" do
    expect(Turbo::StreamsChannel).to receive(:broadcast_replace_to).with(
      "cfdi_invoice", invoice.id,
      target: "cfdi_documents_signal",
      html: '<span id="cfdi_documents_signal" hidden></span>'
    )
    invoice.events.create!(kind: "xml_stored")
  end
end
