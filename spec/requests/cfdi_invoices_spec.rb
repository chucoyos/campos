require "rails_helper"

RSpec.describe "Facturas", type: :request do
  let(:admin) { create(:user, :admin) }
  let(:client) { create(:client) }
  let!(:profile) { create(:client_fiscal_profile, client: client) }
  let(:service) { ServiceCatalogItem.find_by!(kind: "truck_to_yard") }
  let(:lines) do
    {
      "0" => { service_catalog_item_id: service.id, description: "Maniobra camión", quantity: "3", unit_price: "100.00" }
    }
  end

  def create_proforma(for_client: client)
    CfdiInvoicePreparation.call(actor: admin, client_id: for_client.id, lines: lines.values.map(&:symbolize_keys))
  end

  def confirmed_invoice_with_invalid_email
    invoice = create_proforma
    issue = invoice.operations.sole
    CfdiIssueLifecycle.claim(issue.id)
    CfdiIssueLifecycle.confirm(issue.id, response: { "esValido" => true, "uuid" => SecureRandom.uuid, "idComprobante" => 123 })
    invoice.reload
    profile.update_column(:email, "no-es-email")
    CfdiEmailLifecycle.check_recipient(invoice.operations.find_by!(kind: :email).id)
    invoice.reload
  end

  context "solicitud de emisión" do
    let(:issuer) { { "rfc" => "GOYA780416GM0", "legal_name" => "EMPRESA DEMOSTRACIÓN", "tax_regime_code" => "612", "postal_code" => "77500" } }
    let(:invoice) { create_proforma }

    before do
      allow(CfdiIssueOutbox).to receive(:configured_issuer).and_return(issuer)
      allow(CfdiIssueOutbox).to receive(:enabled?).and_return(true)
    end

    it "muestra los datos revisables y registra una sola solicitud administrativa" do
      sign_in admin
      get cfdi_invoice_path(invoice)
      document = Nokogiri::HTML(response.body)
      form = document.at_css("form[action='#{request_issue_cfdi_invoice_path(invoice)}']")
      expect(form.at_css("button")["disabled"]).to be_nil
      expect(form.at_css("input[name='issuer[rfc]']")["value"]).to eq(issuer["rfc"])
      expect(response.body).to include("EMPRESA DEMOSTRACIÓN", profile.rfc, profile.cfdi_use_code)
      expect {
        post request_issue_cfdi_invoice_path(invoice), params: { lock_version: invoice.lock_version, issuer: issuer }
      }.to change { invoice.events.where(kind: "issue_requested").count }.by(1)
      expect(invoice.reload.issuer_snapshot).to eq(issuer)
      expect(invoice.events.find_by!(kind: "issue_requested").actor).to eq(admin)
      expect(invoice).to be_status_queued
      follow_redirect!
      expect(response.body).to include(I18n.t("cfdi_invoices.ui.issue_requested_status"))
      expect(response.body).not_to include(I18n.t("cfdi_invoices.ui.issue_button"), I18n.t("cfdi_invoices.ui.edit"))
      post request_issue_cfdi_invoice_path(invoice), params: { lock_version: 0, issuer: issuer }
      expect(flash[:notice]).to eq(I18n.t("flash.cfdi_invoices.issue_already_requested"))
      expect(invoice.events.where(kind: "issue_requested").count).to eq(1)
    end

    it "encola la emisión al solicitarla sin duplicarla en el despachador" do
      sign_in admin
      operation = invoice.operations.sole
      expect {
        post request_issue_cfdi_invoice_path(invoice), params: { lock_version: invoice.lock_version, issuer: issuer }
      }.to have_enqueued_job(CfdiIssueInvoiceJob).with(operation.id)
      expect(CfdiIssueOutbox.enqueue_now(operation.id)).to be_falsey
    end

    it "consulta solo solicitudes propias y confirma únicamente emisiones verificadas" do
      sign_in admin
      operation = invoice.operations.sole
      post request_issue_cfdi_invoice_path(invoice), params: { lock_version: invoice.lock_version, issuer: issuer }
      get issue_notices_cfdi_invoices_path(format: :json), params: { ids: [ operation.id ] }
      expect(response.parsed_body).to eq([ { "id" => operation.id.to_s, "status" => "pending" } ])
      CfdiIssueLifecycle.claim(operation.id)
      CfdiIssueLifecycle.mark_uncertain(operation.id)
      get issue_notices_cfdi_invoices_path(format: :json), params: { ids: [ operation.id ] }
      expect(response.parsed_body.sole["status"]).to eq("uncertain")
      CfdiIssueLifecycle.confirm(operation.id, response: { "esValido" => true, "uuid" => SecureRandom.uuid, "idComprobante" => 123 })
      get issue_notices_cfdi_invoices_path(format: :json), params: { ids: [ operation.id ] }
      expect(response.parsed_body.sole["status"]).to eq("confirmed")
      sign_out :user
      sign_in create(:user, :admin)
      get issue_notices_cfdi_invoices_path(format: :json), params: { ids: [ operation.id ] }
      expect(response.parsed_body).to be_empty
    end

    it "conserva el seguimiento si la emisión se confirma antes de cargar el detalle" do
      sign_in admin
      operation = invoice.operations.sole
      post request_issue_cfdi_invoice_path(invoice), params: { lock_version: invoice.lock_version, issuer: issuer }
      CfdiIssueLifecycle.claim(operation.id)
      CfdiIssueLifecycle.confirm(operation.id, response: { "esValido" => true, "uuid" => SecureRandom.uuid, "idComprobante" => 123 })
      follow_redirect!
      expect(response.body).to include("data-cfdi-issue-notice-operation-value=\"#{operation.id}\"")
    end

    it "mantiene el botón desactivado y rechaza solicitudes directas cuando las banderas están apagadas" do
      allow(CfdiIssueOutbox).to receive(:enabled?).and_return(false)
      sign_in admin
      get cfdi_invoice_path(invoice)
      form = Nokogiri::HTML(response.body).at_css("form[action='#{request_issue_cfdi_invoice_path(invoice)}']")
      expect(form.at_css("button")["disabled"]).to be_present
      post request_issue_cfdi_invoice_path(invoice), params: { lock_version: invoice.lock_version, issuer: issuer }
      expect(flash[:alert]).to eq(I18n.t("cfdi_invoices.provider.issue_disabled"))
      expect(invoice.events.where(kind: "issue_requested")).to be_empty
    end

    it "rechaza versiones obsoletas, emisores cambiados y solicitudes de clientes" do
      sign_in admin
      old_version = invoice.lock_version
      invoice.touch
      post request_issue_cfdi_invoice_path(invoice), params: { lock_version: old_version, issuer: issuer }
      expect(flash[:alert]).to eq(I18n.t("cfdi_invoices.preparation.stale"))
      post request_issue_cfdi_invoice_path(invoice), params: { lock_version: invoice.lock_version, issuer: issuer.merge("rfc" => "OTRO") }
      expect(flash[:alert]).to eq(I18n.t("cfdi_invoices.issue.issuer_changed"))
      sign_out :user
      sign_in create(:user, :cliente, client: client)
      get cfdi_invoice_path(invoice)
      expect(response.body).not_to include(I18n.t("cfdi_invoices.ui.issue_button"))
      post request_issue_cfdi_invoice_path(invoice), params: { lock_version: invoice.lock_version, issuer: issuer }
      expect(response).to redirect_to(root_path)
      expect(invoice.events.where(kind: "issue_requested")).to be_empty
    end
  end

  context "cancelación fiscal" do
    let(:invoice) { confirmed_invoice_with_invalid_email }

    before do
      sign_in admin
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with("FACTURADOR_CANCEL_OUTBOX_ENABLED").and_return("true")
      allow(ENV).to receive(:[]).with("FACTURADOR_CANCEL_ENABLED").and_return("true")
    end

    it "muestra los cuatro motivos y solicita una cancelación administrativa" do
      get cfdi_invoice_path(invoice)
      document = Nokogiri::HTML(response.body)
      form = document.at_css("form[action='#{request_cancel_cfdi_invoice_path(invoice)}']")
      expect(form.ancestors("dialog").first["aria-labelledby"]).to eq("cfdi-cancellation-title")
      expect(document.at_css("#cfdi_documents_content + #cfdi_invoice_actions")).to be_present
      expect(form.css("select[name='cancellation_motive'] option").map { |option| option["value"] })
        .to eq(CfdiInvoice::CANCELLATION_MOTIVES)
      expect(response.body).to include(
        I18n.t("cfdi_invoices.cancellation.motives.04"),
        I18n.t("cfdi_invoices.cancellation.replacement_uuid")
      )

      expect {
        post request_cancel_cfdi_invoice_path(invoice),
             params: { lock_version: invoice.lock_version, cancellation_motive: "03" }
      }.to have_enqueued_job(CfdiCancelInvoiceJob)
      expect(invoice.reload).to be_status_cancel_pending
      expect(invoice.operations.order(:attempt).where(kind: :cancel).last.events.where(kind: "cancel_requested")).to exist
    end

    it "rechaza motivo 01 sin UUID sustituto y solicitudes de clientes" do
      post request_cancel_cfdi_invoice_path(invoice),
           params: { lock_version: invoice.lock_version, cancellation_motive: "01" }
      expect(flash[:alert]).to eq(I18n.t("cfdi_invoices.cancellation.replacement_required"))
      expect(invoice.reload).to be_status_issued

      sign_out :user
      sign_in create(:user, :cliente, client: client)
      post request_cancel_cfdi_invoice_path(invoice),
           params: { lock_version: invoice.lock_version, cancellation_motive: "02" }
      expect(response).to redirect_to(root_path)
      expect(invoice.reload).to be_status_issued
    end

    it "permite solicitar actualización solamente cuando está pendiente" do
      invoice.update_columns(status: "cancel_pending", remote_status: "Emitido (Espera Cancelación)")
      get cfdi_invoice_path(invoice)
      expect {
        post reconcile_cancel_cfdi_invoice_path(invoice)
      }.to have_enqueued_job(CfdiCancelReconcileJob).with(invoice.id)
      expect(response).to redirect_to(cfdi_invoice_path(invoice))
    end
  end

  it "permite a administración guardar una proforma sin afirmar que se emitió" do
    sign_in admin
    get new_cfdi_invoice_path
    expect(response).to have_http_status(:ok)
    expect {
      post cfdi_invoices_path, params: { cfdi_invoice: { client_id: client.id, lines: lines } }
    }.to change(CfdiInvoice, :count).by(1)
    invoice = CfdiInvoice.last
    expect(response).to redirect_to(cfdi_invoice_path(invoice))
    expect(invoice).to have_attributes(status: "queued", subtotal: 300, tax_amount: 48, total: 348)
    expect(invoice.lines.sole.description).to eq("Maniobra camion")
    expect(invoice.operations.sole).to be_status_pending
    follow_redirect!
    expect(response.body).to include("Maniobra camion")
  end

  it "conserva los datos capturados y no guarda si el concepto no es válido" do
    sign_in admin
    lines["0"][:quantity] = "1.5"
    expect {
      post cfdi_invoices_path, params: { cfdi_invoice: { client_id: client.id, lines: lines } }
    }.not_to change(CfdiInvoice, :count)
    expect(response).to have_http_status(:unprocessable_content)
    expect(response.body).to include(I18n.t("cfdi_invoices.estimate.invalid_line"), "Maniobra camión")
  end

  it "rechaza servicios inactivos y clientes sin perfil fiscal" do
    sign_in admin
    service.update!(active: false)
    post cfdi_invoices_path, params: { cfdi_invoice: { client_id: client.id, lines: lines } }
    expect(response).to have_http_status(:unprocessable_content)
    expect(response.body).to include(I18n.t("cfdi_invoices.preparation.invalid_service"))
    service.update!(active: true)
    profile.destroy!
    post cfdi_invoices_path, params: { cfdi_invoice: { client_id: client.id, lines: lines } }
    expect(response).to have_http_status(:unprocessable_content)
    expect(response.body).to include(I18n.t("cfdi_invoices.preparation.invalid_profile"))
    expect(CfdiInvoice.count).to eq(0)
  end

  it "rechaza datos malformados" do
    sign_in admin
    post cfdi_invoices_path, params: { cfdi_invoice: "inválido" }
    expect(response).to have_http_status(:bad_request)
  end

  it "rechaza descripciones vacías tras la normalización" do
    sign_in admin
    lines["0"][:description] = "& %"
    expect {
      post cfdi_invoices_path, params: { cfdi_invoice: { client_id: client.id, lines: lines } }
    }.not_to change(CfdiInvoice, :count)
    expect(response).to have_http_status(:unprocessable_content)
    expect(response.body).to include(I18n.t("cfdi_invoices.ui.invalid_values"))
  end

  it "impide el acceso a roles operativos" do
    sign_in create(:user, :grua)
    get cfdi_invoices_path
    expect(response).to redirect_to(root_path)
    get new_cfdi_invoice_path
    expect(response).to redirect_to(root_path)
  end

  it "restringe el listado y el detalle al cliente titular y prohíbe crear" do
    own = create_proforma
    other_client = create(:client)
    create(:client_fiscal_profile, client: other_client)
    other = create_proforma(for_client: other_client)
    sign_in create(:user, :cliente, client: client)
    get cfdi_invoices_path
    expect(response.body).to include(client.name)
    expect(response.body).not_to include(other_client.name, I18n.t("cfdi_invoices.ui.new"))
    get cfdi_invoice_path(own)
    expect(response).to have_http_status(:ok)
    get cfdi_invoice_path(other)
    expect(response).to have_http_status(:not_found)
    expect {
      post cfdi_invoices_path, params: { cfdi_invoice: { client_id: client.id, lines: lines } }
    }.not_to change(CfdiInvoice, :count)
    expect(response).to redirect_to(root_path)
  end

  it "oculta secretos y datos arbitrarios de snapshots y errores" do
    invoice = create_proforma
    invoice.operations.sole.update!(
      status: :failed,
      request_snapshot: { "version" => "4.0", "token" => "secreto", "receptor" => { "rfc" => profile.rfc, "password" => "secreto" } },
      response_snapshot: { "uuid" => "123", "token" => "secreto" },
      error_message: "falló secreto"
    )
    invoice.events.create!(kind: "other", details: { "token" => "secreto" })
    sign_in create(:user, :cliente, client: client)
    get cfdi_invoice_path(invoice)
    expect(response.body).to include(profile.rfc, I18n.t("cfdi_invoices.ui.error_generic"))
    expect(response.body).not_to include("secreto", "password")
  end

  it "muestra el estado de correo con un icono accesible, sin texto visible" do
    invoice = create_proforma
    sign_in admin
    get cfdi_invoices_path
    document = Nokogiri::HTML(response.body)
    icon = document.at_css("[role=img][aria-label='#{I18n.t("cfdi_invoices.ui.mail_states.pending")}']")
    expect(icon).to be_present
    expect(icon["class"]).to include("text-red-700")
    expect(icon.at_css("[aria-hidden=true]")).to be_present

    email = invoice.operations.create!(kind: "email", attempt: 1, operation_key: SecureRandom.uuid)
    email.claim!
    email.succeed!
    get cfdi_invoices_path
    icon = Nokogiri::HTML(response.body).at_css("[role=img][aria-label='#{I18n.t("cfdi_invoices.ui.mail_states.succeeded")}']")
    expect(icon["class"]).to include("text-emerald-700")
  end

  it "distingue en el detalle el resultado del último correo sin asumir que un estado incierto fue enviado" do
    invoice = create_proforma
    invoice.update_columns(status: "issued", uuid: SecureRandom.uuid)
    sign_in admin
    get cfdi_invoice_path(invoice)
    icon = Nokogiri::HTML(response.body).at_css("#cfdi_invoice_status [role=img][aria-label='#{I18n.t("cfdi_invoices.ui.mail_states.pending")}']")
    expect(icon["class"]).to include("text-red-700")

    email = invoice.operations.create!(kind: :email, attempt: 1, operation_key: SecureRandom.uuid)
    email.claim!
    email.mark_uncertain!
    get cfdi_invoice_path(invoice)
    icon = Nokogiri::HTML(response.body).at_css("#cfdi_invoice_status [role=img][aria-label='#{I18n.t("cfdi_invoices.ui.mail_states.uncertain")}']")
    expect(icon["class"]).to include("text-red-700")

    email.confirm_uncertain!
    get cfdi_invoice_path(invoice)
    icon = Nokogiri::HTML(response.body).at_css("#cfdi_invoice_status [role=img][aria-label='#{I18n.t("cfdi_invoices.ui.mail_states.succeeded")}']")
    expect(icon["class"]).to include("text-emerald-700")
  end

  it "permite modificar una proforma pendiente y presenta su evento" do
    invoice = create_proforma
    sign_in admin
    get edit_cfdi_invoice_path(invoice)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Maniobra camion")
    lines["0"][:quantity] = "2"
    patch cfdi_invoice_path(invoice), params: { cfdi_invoice: { client_id: client.id, lines: lines, lock_version: invoice.lock_version } }
    expect(response).to redirect_to(cfdi_invoice_path(invoice))
    expect(invoice.reload.total).to eq(232)
    follow_redirect!
    expect(response.body).to include(I18n.t("cfdi_invoices.ui.events_labels.proforma_updated"))
  end

  it "elimina solo proformas pendientes sin emisión y muestra las opciones en el listado" do
    invoice = create_proforma
    sign_in admin
    get cfdi_invoices_path
    expect(response.body).to include(edit_cfdi_invoice_path(invoice), I18n.t("shared.actions.destroy"))
    expect { delete cfdi_invoice_path(invoice) }.to change(CfdiInvoice, :count).by(-1)
    expect(response).to redirect_to(cfdi_invoices_path)
    expect(CfdiInvoiceLine.count).to eq(0)
    expect(CfdiInvoiceOperation.count).to eq(0)
  end

  it "no elimina una factura ya solicitada o emitida ni permite eliminar a otros roles" do
    invoice = create_proforma
    sign_in admin
    CfdiIssueLifecycle.claim(invoice.operations.sole.id)
    expect { delete cfdi_invoice_path(invoice) }.not_to change(CfdiInvoice, :count)
    expect(response).to have_http_status(:redirect)

    issued = confirmed_invoice_with_invalid_email
    expect { delete cfdi_invoice_path(issued) }.not_to change(CfdiInvoice, :count)

    other = create_proforma
    sign_in create(:user, :cliente, client: client)
    expect { delete cfdi_invoice_path(other) }.not_to change(CfdiInvoice, :count)
  end

  it "rechaza una edición obsoleta sin perder los datos capturados" do
    invoice = create_proforma
    sign_in admin
    old_version = invoice.lock_version
    invoice.touch
    patch cfdi_invoice_path(invoice), params: { cfdi_invoice: { client_id: client.id, lines: lines, lock_version: old_version } }
    expect(response).to have_http_status(:unprocessable_content)
    expect(response.body).to include(I18n.t("cfdi_invoices.preparation.stale"), "Maniobra camión")
    expect(invoice.reload.events).to be_empty
  end

  it "impide editar al cliente y después del reclamo" do
    invoice = create_proforma
    sign_in create(:user, :cliente, client: client)
    get edit_cfdi_invoice_path(invoice)
    expect(response).to redirect_to(root_path)
    patch cfdi_invoice_path(invoice), params: { cfdi_invoice: { client_id: client.id, lines: lines, lock_version: invoice.lock_version } }
    expect(response).to redirect_to(root_path)
    sign_out :user
    sign_in admin
    CfdiIssueLifecycle.claim(invoice.operations.sole.id)
    patch cfdi_invoice_path(invoice), params: { cfdi_invoice: { client_id: client.id, lines: lines, lock_version: invoice.lock_version } }
    expect(response).to redirect_to(cfdi_invoice_path(invoice))
    expect(flash[:alert]).to eq(I18n.t("cfdi_invoices.preparation.not_editable"))
    expect(invoice.reload.lines.sole.description).to eq("Maniobra camion")
  end

  it "informa cuando el reclamo gana después de autorizar la edición" do
    invoice = create_proforma
    sign_in admin
    allow(CfdiInvoicePreparation).to receive(:update).and_wrap_original do |original, **arguments|
      CfdiIssueLifecycle.claim(invoice.operations.sole.id)
      original.call(**arguments)
    end
    patch cfdi_invoice_path(invoice), params: { cfdi_invoice: { client_id: client.id, lines: lines, lock_version: invoice.lock_version } }
    expect(response).to redirect_to(cfdi_invoice_path(invoice))
    expect(flash[:alert]).to eq(I18n.t("cfdi_invoices.preparation.not_editable"))
    expect(invoice.reload).to be_status_processing
  end

  it "advierte que una emisión interrumpida o incierta requiere revisión antes de reemitir" do
    invoice = create_proforma
    sign_in admin
    CfdiIssueLifecycle.claim(invoice.operations.sole.id)
    get cfdi_invoice_path(invoice)
    expect(response.body).to include(I18n.t("cfdi_invoices.ui.processing_warning"))
    CfdiIssueLifecycle.mark_uncertain(invoice.operations.sole.id)
    get cfdi_invoice_path(invoice)
    expect(response.body).to include(I18n.t("cfdi_invoices.ui.uncertain_warning"))
  end

  it "permite solicitar un reintento seguro desde el detalle y oculta el error anterior" do
    invoice = confirmed_invoice_with_invalid_email
    previous = invoice.operations.find_by!(kind: :email)
    sign_in admin
    get cfdi_invoice_path(invoice)
    expect(response.body).to include(I18n.t("cfdi_invoices.ui.retry_email"))
    post retry_email_cfdi_invoice_path(invoice), params: { email_operation_id: { id: previous.id } }
    expect(flash[:alert]).to eq(I18n.t("cfdi_invoices.email.not_retryable"))
    expect(invoice.operations.where(kind: :email).count).to eq(1)
    profile.update!(email: "corregido@example.com")
    expect {
      post retry_email_cfdi_invoice_path(invoice), params: { email_operation_id: previous.id }
    }.to change { invoice.operations.where(kind: :email).count }.by(1)
    expect(response).to redirect_to(cfdi_invoice_path(invoice))
    expect(flash[:notice]).to eq(I18n.t("flash.cfdi_invoices.email_retry_requested"))
    expect(invoice.operations.find_by!(kind: :email, attempt: 2)).to be_status_pending
    follow_redirect!
    expect(response.body).to include(I18n.t("cfdi_invoices.ui.events_labels.email_retry_requested"))
    expect(response.body).not_to include(I18n.t("cfdi_invoices.email.invalid_recipient"), I18n.t("cfdi_invoices.ui.retry_email"))
    post retry_email_cfdi_invoice_path(invoice), params: { email_operation_id: previous.id }
    expect(flash[:alert]).to eq(I18n.t("cfdi_invoices.email.not_retryable"))
    expect(invoice.operations.where(kind: :email).count).to eq(2)
  end

  it "no ofrece ni permite reintentar al cliente u otros roles" do
    invoice = confirmed_invoice_with_invalid_email
    previous = invoice.operations.find_by!(kind: :email)
    sign_in create(:user, :cliente, client: client)
    get cfdi_invoice_path(invoice)
    expect(response.body).not_to include(I18n.t("cfdi_invoices.ui.retry_email"))
    post retry_email_cfdi_invoice_path(invoice), params: { email_operation_id: previous.id }
    expect(response).to redirect_to(root_path)
    expect(invoice.operations.where(kind: :email).count).to eq(1)
    sign_out :user
    sign_in create(:user, :grua)
    post retry_email_cfdi_invoice_path(invoice), params: { email_operation_id: previous.id }
    expect(response).to have_http_status(:not_found)
  end

  it "no ofrece ni permite reintentar un envío incierto" do
    invoice = create_proforma
    issue = invoice.operations.sole
    CfdiIssueLifecycle.claim(issue.id)
    CfdiIssueLifecycle.confirm(issue.id, response: { "esValido" => true, "uuid" => SecureRandom.uuid, "idComprobante" => 123 })
    email = invoice.operations.find_by!(kind: :email)
    email.claim!
    email.mark_uncertain!
    sign_in admin
    get cfdi_invoice_path(invoice)
    expect(response.body).not_to include(I18n.t("cfdi_invoices.ui.retry_email"))
    post retry_email_cfdi_invoice_path(invoice), params: { email_operation_id: email.id }
    expect(flash[:alert]).to eq(I18n.t("cfdi_invoices.email.not_retryable"))
    expect(invoice.operations.where(kind: :email).count).to eq(1)
  end

  it "permite al administrador reenviar el correo de una factura emitida y rechaza a otros roles" do
    invoice = confirmed_invoice_with_invalid_email
    allow(ENV).to receive(:[]).and_call_original
    %w[FACTURADOR_EMAIL_OUTBOX_ENABLED FACTURADOR_EMAIL_ENABLED FACTURADOR_EMAIL_CONTRACT_VALIDATED].each do |name|
      allow(ENV).to receive(:[]).with(name).and_return("true")
    end
    sign_in create(:user, :cliente, client: client)
    post resend_email_cfdi_invoice_path(invoice)
    expect(response).to redirect_to(root_path)
    expect(invoice.operations.where(kind: :email).count).to eq(1)
    sign_out :user
    sign_in admin
    post resend_email_cfdi_invoice_path(invoice)
    expect(response).to redirect_to(cfdi_invoice_path(invoice))
    expect(flash[:notice]).to eq(I18n.t("flash.cfdi_invoices.email_resend_requested"))
    expect(invoice.operations.where(kind: :email).count).to eq(2)
  end

  it "muestra una factura emitida sin texto de emisión pendiente y con la tarjeta de documentos" do
    invoice = create_proforma
    issue = invoice.operations.sole
    CfdiIssueLifecycle.claim(issue.id)
    CfdiIssueLifecycle.confirm(issue.id, response: { "esValido" => true, "uuid" => SecureRandom.uuid, "idComprobante" => 123 })
    sign_in admin
    get cfdi_invoice_path(invoice)
    expect(response.body).to include(I18n.t("cfdi_invoices.ui.documents_pending"), sync_documents_cfdi_invoice_path(invoice))
    expect(response.body).not_to include(I18n.t("cfdi_invoices.ui.issue_requested_hint"))
  end

  it "informa a administración cuando falla la sincronización automática" do
    invoice = confirmed_invoice_with_invalid_email
    invoice.operations.find_by!(kind: :sync_documents).update!(
      error_message: I18n.t("cfdi_invoices.documents.auto_exhausted")
    )
    sign_in admin
    get cfdi_invoice_path(invoice)
    expect(response.body).to include(I18n.t("cfdi_invoices.documents.auto_exhausted"))
    sign_out :user
    sign_in create(:user, :cliente, client: client)
    get cfdi_invoice_path(invoice)
    expect(response.body).not_to include(I18n.t("cfdi_invoices.documents.auto_exhausted"))
  end

  it "actualiza documentos con acceso limitado al propietario y controles según el rol" do
    invoice = create_proforma
    issue = invoice.operations.sole
    CfdiIssueLifecycle.claim(issue.id)
    allow(CfdiDocumentsOutbox).to receive(:enabled?).and_return(true)
    CfdiIssueLifecycle.confirm(issue.id, response: { "esValido" => true, "uuid" => SecureRandom.uuid, "idComprobante" => 123 })
    invoice.reload.xml_file.attach(io: StringIO.new("<xml/>"), filename: "factura.xml", content_type: "application/xml")

    sign_in admin
    get documents_cfdi_invoice_path(invoice)
    expect(response).to have_http_status(:ok)
    expect(response.headers["Cache-Control"]).to include("no-store")
    expect(response.body).to include(I18n.t("cfdi_invoices.ui.download_xml"), I18n.t("cfdi_invoices.ui.documents_preparing"))
    expect(response.body).not_to include(I18n.t("cfdi_invoices.ui.download_pdf"))
    expect(response.body).to include(sync_documents_cfdi_invoice_path(invoice))

    invoice.operations.find_by!(kind: :sync_documents).update!(error_message: "Error reservado a administración")
    sign_out :user
    sign_in create(:user, :cliente, client: client)
    get documents_cfdi_invoice_path(invoice)
    expect(response.body).to include(I18n.t("cfdi_invoices.ui.documents_retrying"))
    expect(response.body).not_to include("Error reservado a administración", sync_documents_cfdi_invoice_path(invoice))

    invoice.operations.find_by!(kind: :sync_documents).fail_preflight!
    get documents_cfdi_invoice_path(invoice)
    expect(response.body).to include(I18n.t("cfdi_invoices.ui.documents_unavailable"), 'data-cfdi-documents-active="false"')
    expect(response.body).to include(I18n.t("cfdi_invoices.ui.download_xml"))

    sign_out :user
    sign_in create(:user, :cliente, client: create(:client))
    get documents_cfdi_invoice_path(invoice)
    expect(response).to have_http_status(:not_found)
  end

  it "no presenta sincronización automática en curso si está deshabilitada" do
    invoice = confirmed_invoice_with_invalid_email
    allow(CfdiDocumentsOutbox).to receive(:enabled?).and_return(false)
    sign_in admin
    get documents_cfdi_invoice_path(invoice)
    expect(response.body).to include(I18n.t("cfdi_invoices.ui.documents_pending"), 'data-cfdi-documents-active="false"')
    expect(response.body).not_to include(I18n.t("cfdi_invoices.ui.documents_preparing"))
  end

  context "actualización en vivo" do
    before do
      allow(CfdiIssueOutbox).to receive(:configured_issuer).and_return({ "rfc" => "GOYA780416GM0" })
    end

    it "muestra el progreso de emisión solo mientras la factura está en curso" do
      sign_in admin
      invoice = create_proforma
      invoice.events.create!(kind: "issue_requested", actor: admin)
      get issuing_cfdi_invoices_path
      expect(response.body).to include("cfdi_issue_progress", "fixed inset-0", "cfdi-logo-line")
      invoice.update_columns(status: CfdiInvoice.statuses[:issued], uuid: SecureRandom.uuid)
      get issuing_cfdi_invoices_path
      expect(response.body).to include("class=\"hidden\"")
      expect(response.body).not_to include(invoice.client.name)
    end

    it "muestra serie y folio como encabezado dentro del estado en vivo" do
      sign_in admin
      invoice = create_proforma
      invoice.operations.find_by!(kind: :issue).update_columns(status: "succeeded", request_snapshot: { "serie" => "MZ" }, response_snapshot: { "folio" => "62" })
      get cfdi_invoice_path(invoice)
      heading = Nokogiri::HTML(response.body).at_css("#cfdi_invoice_status h1")
      expect(heading&.text&.strip).to eq("MZ 62")
    end
  end

  context "listado y filtros" do
    let(:other_client) { create(:client) }
    let!(:other_profile) { create(:client_fiscal_profile, client: other_client, rfc: "BBB800101AB1", legal_name: "OTRA EMPRESA SA DE CV") }
    let(:blank_dates) { { from_date: 2.days.ago.to_date.iso8601, to_date: Date.current.iso8601 } }

    def issued_invoice(for_client: client, created_at: Time.current, serie: "MZ", folio: "55")
      invoice = create_proforma(for_client: for_client)
      invoice.update_columns(created_at: created_at, uuid: SecureRandom.uuid, status: "issued")
      invoice.operations.sole.update_columns(status: "succeeded", request_snapshot: { "serie" => serie }, response_snapshot: { "folio" => folio })
      invoice
    end

    before { sign_in admin }

    it "muestra serie y folio como enlaces y filtra por el día actual de forma predeterminada" do
      today = issued_invoice(folio: "55")
      old = issued_invoice(created_at: 2.days.ago, folio: "40")

      get cfdi_invoices_path
      expect(response.body).to include(cfdi_invoice_path(today), ">55<")
      expect(response.body).not_to include(cfdi_invoice_path(old))

      get cfdi_invoices_path, params: { from_date: "", to_date: "" }
      expect(response.body).to include(cfdi_invoice_path(today))
      expect(response.body).not_to include(cfdi_invoice_path(old))

      get cfdi_invoices_path, params: blank_dates
      expect(response.body).to include(cfdi_invoice_path(today), cfdi_invoice_path(old))
    end

    it "filtra por serie, folio, UUID, razón social y RFC" do
      today = issued_invoice(folio: "55")
      other = issued_invoice(for_client: other_client, serie: "AB", folio: "77")
      uuid_fragment = today.reload.uuid[0, 8]

      get cfdi_invoices_path, params: blank_dates.merge(folio: "77")
      expect(response.body).to include(cfdi_invoice_path(other))
      expect(response.body).not_to include(cfdi_invoice_path(today))

      get cfdi_invoices_path, params: blank_dates.merge(serie: "mz")
      expect(response.body).to include(cfdi_invoice_path(today))
      expect(response.body).not_to include(cfdi_invoice_path(other))

      get cfdi_invoices_path, params: blank_dates.merge(uuid: uuid_fragment)
      expect(response.body).to include(cfdi_invoice_path(today))
      expect(response.body).not_to include(cfdi_invoice_path(other))

      get cfdi_invoices_path, params: blank_dates.merge(legal_name: "otra empresa")
      expect(response.body).to include(cfdi_invoice_path(other))
      expect(response.body).not_to include(cfdi_invoice_path(today))

      get cfdi_invoices_path, params: blank_dates.merge(rfc: profile.rfc)
      expect(response.body).to include(cfdi_invoice_path(today))
      expect(response.body).not_to include(cfdi_invoice_path(other))
    end
  end
end
