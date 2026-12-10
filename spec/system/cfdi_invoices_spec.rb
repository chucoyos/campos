require "rails_helper"

RSpec.describe "Captura de proformas", type: :system do
  include Warden::Test::Helpers

  before do
    driven_by :selenium, using: :headless_chrome, screen_size: [ 390, 844 ]
    @admin = create(:user, :admin)
    login_as(@admin, scope: :user)
  end

  after { page.driver.quit }

  it "mantiene el regreso al listado arriba en facturas emitidas y pendientes de cancelación" do
    client = create(:client)
    create(:client_fiscal_profile, client: client)
    service = ServiceCatalogItem.find_by!(kind: "truck_to_yard")
    invoice = CfdiInvoicePreparation.call(
      actor: @admin, client_id: client.id,
      lines: [ { service_catalog_item_id: service.id, description: "Maniobra", quantity: "1", unit_price: "100" } ]
    )
    issue = invoice.operations.sole
    CfdiIssueLifecycle.claim(issue.id)
    CfdiIssueLifecycle.confirm(issue.id, response: { "esValido" => true, "uuid" => SecureRandom.uuid, "idComprobante" => 123 })

    [ [ 390, 844 ], [ 1366, 768 ] ].each do |width, height|
      page.driver.browser.manage.window.resize_to(width, height)
      visit cfdi_invoice_path(invoice)
      link = find_link(I18n.t("cfdi_invoices.ui.back_to_list"), href: cfdi_invoices_path)
      issued_rect = link.native.rect
      expect(issued_rect.height).to be >= 48
      expect(link).to have_css(".material-symbols-outlined", text: "arrow_back")

      invoice.reload.request_cancellation!
      visit cfdi_invoice_path(invoice)
      link = find_link(I18n.t("cfdi_invoices.ui.back_to_list"), href: cfdi_invoices_path)
      pending_rect = link.native.rect
      expect(pending_rect.x).to be_within(1).of(issued_rect.x)
      expect(pending_rect.y).to be_within(1).of(issued_rect.y)
      expect(page.evaluate_script("document.documentElement.scrollWidth <= document.documentElement.clientWidth")).to be(true)
      invoice.reload.reject_cancellation!
    end
    click_link I18n.t("cfdi_invoices.ui.back_to_list")
    expect(page).to have_current_path(cfdi_invoices_path)
  end

  it "muestra el progreso de emisión solicitada solo en las vistas de facturas" do
    client = create(:client)
    invoice = CfdiInvoice.create!(client: client, created_by: @admin, subtotal: 0, tax_amount: 0, total: 0)
    invoice.events.create!(kind: "issue_requested", actor: @admin)
    visit root_path
    expect(page).to have_no_css("#cfdi_issue_progress", visible: :all)
    visit cfdi_invoices_path
    expect(page).to have_css("#cfdi_issue_progress", text: I18n.t("cfdi_invoices.ui.issue_progress.title"), visible: :all)
    expect(page).to have_css("#cfdi_issue_progress .cfdi-logo-globe")
  end

  it "actualiza cada documento sin recargar la factura, incluso sin señal del canal" do
    invoice = CfdiInvoice.create!(client: create(:client), created_by: @admin, subtotal: 0, tax_amount: 0, total: 0)
    issue = invoice.operations.create!(kind: :issue, attempt: 1, operation_key: SecureRandom.uuid)
    invoice.events.create!(kind: "issue_requested", actor: @admin, cfdi_invoice_operation: issue)
    allow(CfdiDocumentsOutbox).to receive(:enabled?).and_return(true)
    CfdiIssueLifecycle.claim(issue.id)
    visit cfdi_invoice_path(invoice)
    page.execute_script("window.cfdiDocumentPageMarker = 'sin recarga'")

    CfdiIssueLifecycle.confirm(issue.id, response: { "esValido" => true, "uuid" => SecureRandom.uuid, "idComprobante" => 123 })
    expect(page).to have_content(I18n.t("cfdi_invoices.ui.documents_preparing"), wait: 12)

    invoice.reload.xml_file.attach(io: StringIO.new("<xml/>"), filename: "factura.xml", content_type: "application/xml")
    expect(page).to have_link(I18n.t("cfdi_invoices.ui.download_xml"), wait: 12)
    expect(page).to have_no_link(I18n.t("cfdi_invoices.ui.download_pdf"))

    invoice.reload.pdf_file.attach(io: StringIO.new("%PDF-1.7"), filename: "factura.pdf", content_type: "application/pdf")
    page.execute_script("document.getElementById('cfdi_documents_signal').replaceWith(document.getElementById('cfdi_documents_signal').cloneNode())")
    expect(page).to have_link(I18n.t("cfdi_invoices.ui.download_pdf"), wait: 5)
    expect(page).to have_no_content(I18n.t("cfdi_invoices.ui.documents_preparing"))
    expect(page.evaluate_script("window.cfdiDocumentPageMarker")).to eq("sin recarga")
  end

  it "recupera documentos al volver la conexión aun sin sondeo activo" do
    invoice = CfdiInvoice.create!(client: create(:client), created_by: @admin, subtotal: 0, tax_amount: 0, total: 0)
    issue = invoice.operations.create!(kind: :issue, attempt: 1, operation_key: SecureRandom.uuid)
    allow(CfdiDocumentsOutbox).to receive(:enabled?).and_return(false)
    CfdiIssueLifecycle.claim(issue.id)
    CfdiIssueLifecycle.confirm(issue.id, response: { "esValido" => true, "uuid" => SecureRandom.uuid, "idComprobante" => 123 })
    visit cfdi_invoice_path(invoice)
    expect(page).to have_css('#cfdi_documents_content[data-cfdi-documents-active="false"]')

    invoice.reload.xml_file.attach(io: StringIO.new("<xml/>"), filename: "factura.xml", content_type: "application/xml")
    page.execute_script("window.dispatchEvent(new Event('online'))")
    expect(page).to have_link(I18n.t("cfdi_invoices.ui.download_xml"), wait: 5)
  end

  it "calcula conceptos gravados y no gravados y guarda la descripción normalizada" do
    client = create(:client)
    create(:client_fiscal_profile, client: client)
    untaxed = ServiceCatalogItem.find_by!(kind: "yard_to_truck")
    untaxed.update!(tax_object: "01")
    visit new_cfdi_invoice_path
    [ [ 390, 844 ], [ 1366, 768 ] ].each do |width, height|
      page.driver.browser.manage.window.resize_to(width, height)
      expect(page.evaluate_script("document.documentElement.scrollWidth <= document.documentElement.clientWidth")).to be(true)
      all("form input:not([type=hidden]), form select, form textarea, form button").each do |field|
        expect(field.native.rect.height).to be >= 48
      end
    end
    page.driver.browser.manage.window.resize_to(390, 844)
    select client.name, from: "cfdi_client"
    select "Camión-piso", from: "service_editor"
    fill_in "quantity_editor", with: "3"
    fill_in "description_editor", with: "Maniobra camión"
    click_button I18n.t("cfdi_invoices.ui.add_line")
    select untaxed.name, from: "service_editor"
    fill_in "price_editor", with: "20.00"
    click_button I18n.t("cfdi_invoices.ui.add_line")
    expect(page).to have_css("[data-cfdi-form-target='total']", text: "$368.00 MXN")
    click_button I18n.t("cfdi_invoices.ui.save")
    expect(page).to have_content("Maniobra camion")
    expect(page).to have_content("$368.00")
  end

  it "redondea el IVA por concepto y recalcula al quitar una línea" do
    visit new_cfdi_invoice_path
    select "Camión-piso", from: "service_editor"
    fill_in "price_editor", with: "0.04"
    click_button I18n.t("cfdi_invoices.ui.add_line")
    select "Camión-piso", from: "service_editor"
    fill_in "price_editor", with: "0.04"
    click_button I18n.t("cfdi_invoices.ui.add_line")
    expect(page).to have_css("[data-cfdi-form-target='tax']", text: "$0.02 MXN")
    expect(page).to have_css("[data-cfdi-form-target='total']", text: "$0.10 MXN")
    all("[data-action='cfdi-form#toggleMenu']").last.click
    click_button I18n.t("cfdi_invoices.ui.delete_line")
    expect(page).to have_css("[data-cfdi-form-target='total']", text: "$0.05 MXN")
  end

  it "edita la proforma conservando sus precios hasta que el usuario los cambie" do
    client = create(:client)
    create(:client_fiscal_profile, client: client)
    service = ServiceCatalogItem.find_by!(kind: "truck_to_yard")
    invoice = CfdiInvoicePreparation.call(
      actor: @admin, client_id: client.id,
      lines: [ { service_catalog_item_id: service.id, description: "Original", quantity: "1", unit_price: "42.50" } ]
    )
    visit cfdi_invoice_path(invoice)
    click_link I18n.t("cfdi_invoices.ui.edit")
    all("[data-action='cfdi-form#toggleMenu']").first.click
    click_button I18n.t("cfdi_invoices.ui.edit_line")
    expect(page).to have_field("price_editor", with: "42.5")
    fill_in "quantity_editor", with: "2"
    click_button I18n.t("cfdi_invoices.ui.add_line")
    expect(page).to have_css("[data-cfdi-form-target='total']", text: "$98.60 MXN")
    click_button I18n.t("cfdi_invoices.ui.save")
    expect(page).to have_content(I18n.t("flash.cfdi_invoices.updated"))
    expect(page).to have_content("$98.60")
    expect(invoice.reload.lines.sole.quantity).to eq(2)
  end

  it "solicita un reintento de correo desde una pantalla móvil" do
    client = create(:client)
    profile = create(:client_fiscal_profile, client: client)
    service = ServiceCatalogItem.find_by!(kind: "truck_to_yard")
    invoice = CfdiInvoicePreparation.call(
      actor: @admin, client_id: client.id,
      lines: [ { service_catalog_item_id: service.id, description: "Maniobra", quantity: "1", unit_price: "100" } ]
    )
    issue = invoice.operations.sole
    CfdiIssueLifecycle.claim(issue.id)
    CfdiIssueLifecycle.confirm(issue.id, response: { "esValido" => true, "uuid" => SecureRandom.uuid, "idComprobante" => 123 })
    email = invoice.operations.find_by!(kind: :email)
    profile.update_column(:email, "no-es-email")
    CfdiEmailLifecycle.check_recipient(email.id)
    profile.update!(email: "corregido@example.com")

    visit cfdi_invoice_path(invoice)
    button = find_button(I18n.t("cfdi_invoices.ui.retry_email"))
    expect(button.native.rect.height).to be >= 48
    expect(page).to have_link(I18n.t("cfdi_invoices.ui.edit_fiscal_profile"), href: edit_client_fiscal_profile_path(client))
    button.click
    expect(page).to have_content(I18n.t("flash.cfdi_invoices.email_retry_requested"))
    expect(page).to have_no_button(I18n.t("cfdi_invoices.ui.retry_email"))
    expect(invoice.operations.find_by!(kind: :email, attempt: 2)).to be_status_pending
  end

  it "revisa y solicita una emisión desde una pantalla móvil" do
    client = create(:client)
    create(:client_fiscal_profile, client: client)
    service = ServiceCatalogItem.find_by!(kind: "truck_to_yard")
    invoice = CfdiInvoicePreparation.call(
      actor: @admin, client_id: client.id,
      lines: [ { service_catalog_item_id: service.id, description: "Maniobra", quantity: "1", unit_price: "100" } ]
    )
    issuer = { "rfc" => "GOYA780416GM0", "legal_name" => "EMPRESA DEMOSTRACIÓN", "tax_regime_code" => "612", "postal_code" => "77500" }
    allow(CfdiIssueOutbox).to receive(:enabled?).and_return(true)
    allow(CfdiIssueOutbox).to receive(:configured_issuer).and_return(issuer)

    visit cfdi_invoice_path(invoice)
    expect(page).to have_content("EMPRESA DEMOSTRACIÓN")
    expect(page.evaluate_script("document.documentElement.scrollWidth <= document.documentElement.clientWidth")).to be(true)
    button = find_button(I18n.t("cfdi_invoices.ui.issue_button"))
    expect(button.native.rect.height).to be >= 48
    button.click
    within("dialog[open]") do
      click_button I18n.t("shared.confirm_dialog.cancel")
    end
    expect(invoice.events.where(kind: "issue_requested")).to be_empty
    button.click
    within("dialog[open]") do
      expect(page).to have_content(I18n.t("cfdi_invoices.ui.issue_confirm"))
      click_button I18n.t("shared.confirm_dialog.confirm")
    end
    expect(page).to have_content(I18n.t("flash.cfdi_invoices.issue_requested"))
    expect(page).to have_no_button(I18n.t("cfdi_invoices.ui.issue_button"))
    expect(invoice.reload.issuer_snapshot).to eq(issuer)
    expect(invoice.events.where(kind: "issue_requested").count).to eq(1)
  end
end
