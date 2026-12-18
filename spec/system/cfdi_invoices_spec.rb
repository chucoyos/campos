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

  it "muestra avisos verdes y alertas rojas con texto claro" do
    colors_script = <<~JS
      (() => {
        const element = document.querySelector("#flash-messages [role=status]")
        const canvas = document.createElement("canvas")
        const context = canvas.getContext("2d")
        context.fillStyle = getComputedStyle(element).backgroundColor
        context.fillRect(0, 0, 1, 1)
        return { background: [...context.getImageData(0, 0, 1, 1).data], color: getComputedStyle(element).color }
      })()
    JS
    visit new_cfdi_invoice_path
    select "Camión-piso", from: "service_editor"
    click_button I18n.t("cfdi_invoices.ui.add_line")
    expect(page).to have_css("#flash-messages [role=status]", text: I18n.t("cfdi_invoices.ui.line_added"))
    notice = page.evaluate_script(colors_script)
    expect(notice["background"][1]).to be > notice["background"][0]
    expect(notice["background"][3]).to eq(255)
    expect(notice["color"]).to eq("rgb(255, 255, 255)")

    logout(:user)
    login_as(create(:user, :cliente), scope: :user)
    visit users_path
    expect(page).to have_css("#flash-messages [role=status]")
    alert = page.evaluate_script(colors_script)
    expect(alert["background"][0]).to be > alert["background"][1]
    expect(alert["background"][3]).to eq(255)
    expect(alert["color"]).to eq("rgb(255, 255, 255)")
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
    fill_in "cfdi_client", with: client.name
    find("#cfdi_client").send_keys(:enter)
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

  it "avisa al agregar cada concepto y desplaza la vista hasta el último" do
    [ [ 390, 844 ], [ 1366, 768 ] ].each do |width, height|
      page.driver.browser.manage.window.resize_to(width, height)
      visit new_cfdi_invoice_path
      click_button I18n.t("cfdi_invoices.ui.add_line")
      expect(page).to have_no_css("#flash-messages [role=status]", text: I18n.t("cfdi_invoices.ui.line_added"))

      2.times do |index|
        select "Camión-piso", from: "service_editor"
        fill_in "description_editor", with: "Concepto #{index + 1}"
        click_button I18n.t("cfdi_invoices.ui.add_line")
        expect(page).to have_css("#flash-messages [role=status]", text: I18n.t("cfdi_invoices.ui.line_added"), count: 1)
        position = page.evaluate_script(<<~JS)
          (() => {
            const item = document.querySelectorAll('[data-cfdi-form-target="item"]')[#{index}].getBoundingClientRect()
            return { top: item.top, bottom: item.bottom, height: window.innerHeight }
          })()
        JS
        expect(position["top"]).to be >= 0
        expect(position["bottom"]).to be <= position["height"]
      end
      expect(page).to have_css('[data-cfdi-form-target="item"]', count: 2)
    end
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
    button.click
    expect(page).to have_content(I18n.t("flash.cfdi_invoices.email_retry_requested"))
    expect(page).to have_no_button(I18n.t("cfdi_invoices.ui.retry_email"))
    expect(invoice.operations.find_by!(kind: :email, attempt: 2)).to be_status_pending
  end

  it "agrupa acciones debajo de documentos y solicita la cancelación desde un diálogo accesible" do
    client = create(:client)
    create(:client_fiscal_profile, client: client)
    invoice = CfdiInvoice.create!(client: client, created_by: @admin, subtotal: 0, tax_amount: 0, total: 0)
    issue = invoice.operations.create!(kind: :issue, attempt: 1, operation_key: SecureRandom.uuid)
    allow(CfdiCancelOutbox).to receive(:enabled?).and_return(true)
    allow(CfdiEmailOutbox).to receive(:enabled?).and_return(true)
    CfdiIssueLifecycle.claim(issue.id)
    CfdiIssueLifecycle.confirm(issue.id, response: { "esValido" => true, "uuid" => SecureRandom.uuid, "idComprobante" => 123 })
    email = invoice.operations.find_by!(kind: :email)
    email.claim!
    email.succeed!
    visit cfdi_invoice_path(invoice)
    expect(page).to have_css("#cfdi_documents_content + #cfdi_invoice_actions")
    [ [ 390, 844 ], [ 1366, 768 ] ].each do |width, height|
      page.driver.browser.manage.window.resize_to(width, height)
      layout = page.evaluate_script(<<~JS)
        (() => {
          const documents = document.querySelector("#cfdi_documents_content").getBoundingClientRect()
          const actions = document.querySelector("#cfdi_invoice_actions").getBoundingClientRect()
          const cancel = document.querySelector("#cfdi_invoice_actions [data-action='modal#open']").getBoundingClientRect()
          return { gap: actions.top - documents.bottom, right: actions.right - cancel.right }
        })()
      JS
      expect(layout["gap"]).to be >= 20
      expect(layout["right"]).to be_within(1).of(0)
    end
    page.driver.browser.manage.window.resize_to(390, 844)
    within("#cfdi_invoice_actions") do
      expect(page).to have_button(I18n.t("cfdi_invoices.ui.resend_email"))
      click_button I18n.t("cfdi_invoices.cancellation.title")
    end
    replacement = SecureRandom.uuid
    within("dialog[open]") do
      expect(page).to have_content(I18n.t("cfdi_invoices.cancellation.warning"))
      expect(page).to have_select("cancellation_motive", selected: I18n.t("cfdi_invoices.cancellation.motives.02"))
      expect(page).to have_no_field("replacement_uuid")
      select I18n.t("cfdi_invoices.cancellation.motives.01"), from: "cancellation_motive"
      expect(page).to have_field("replacement_uuid", with: "")
      expect(find_field("replacement_uuid")[:required]).to be_truthy
      fill_in "replacement_uuid", with: SecureRandom.uuid
      select I18n.t("cfdi_invoices.cancellation.motives.02"), from: "cancellation_motive"
      select I18n.t("cfdi_invoices.cancellation.motives.01"), from: "cancellation_motive"
      expect(page).to have_field("replacement_uuid", with: "")
      fill_in "replacement_uuid", with: replacement
      expect(page.evaluate_script("document.documentElement.scrollWidth <= document.documentElement.clientWidth")).to be(true)
    end
    invoice.reload.xml_file.attach(io: StringIO.new("<xml/>"), filename: "factura.xml", content_type: "application/xml")
    page.execute_script("document.getElementById('cfdi_documents_signal').replaceWith(document.getElementById('cfdi_documents_signal').cloneNode())")
    expect(page).to have_link(I18n.t("cfdi_invoices.ui.download_xml"), wait: 5)
    within("dialog[open]") do
      expect(page).to have_field("replacement_uuid", with: replacement)
      find("button[aria-label='#{I18n.t("cfdi_invoices.cancellation.close")}']").click
    end
    expect(page).to have_no_css("dialog[open]")
    expect(page).to have_css("#cfdi_invoice_actions input[name=lock_version][value='#{invoice.reload.lock_version}']", visible: :all, wait: 5)
    click_button I18n.t("cfdi_invoices.cancellation.title")
    within("dialog[open]") do
      select I18n.t("cfdi_invoices.cancellation.motives.01"), from: "cancellation_motive"
      fill_in "replacement_uuid", with: replacement
      click_button I18n.t("cfdi_invoices.cancellation.request")
    end
    expect(page).to have_content(I18n.t("cfdi_invoices.cancellation.requested_title"))
    expect(invoice.reload.status).to eq("cancel_pending")
    expect(invoice.replacement_uuid).to eq(replacement)
  end

  it "actualiza el color del correo y sus acciones sin recargar la factura" do
    client = create(:client)
    create(:client_fiscal_profile, client: client)
    invoice = CfdiInvoice.create!(client: client, created_by: @admin, subtotal: 0, tax_amount: 0, total: 0)
    issue = invoice.operations.create!(kind: :issue, attempt: 1, operation_key: SecureRandom.uuid)
    allow(CfdiEmailOutbox).to receive(:enabled?).and_return(true)
    CfdiIssueLifecycle.claim(issue.id)
    CfdiIssueLifecycle.confirm(issue.id, response: { "esValido" => true, "uuid" => SecureRandom.uuid, "idComprobante" => 123 })
    email = invoice.operations.find_by!(kind: :email)
    visit cfdi_invoice_path(invoice)
    expect(page).to have_css("#cfdi_invoice_status [role=img].text-red-700")
    page.execute_script("window.cfdiMailPageMarker = 'sin recarga'")
    email.claim!
    email.succeed!
    invoice.events.create!(kind: "email_succeeded", cfdi_invoice_operation: email)
    expect(page).to have_css("#cfdi_invoice_status [role=img].text-emerald-700", wait: 12)
    expect(page).to have_button(I18n.t("cfdi_invoices.ui.resend_email"), wait: 12)
    expect(page.evaluate_script("window.cfdiMailPageMarker")).to eq("sin recarga")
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
    expect(page).to have_no_css("#flash-messages", text: I18n.t("flash.cfdi_invoices.issue_confirmed"))
    operation = invoice.operations.find_by!(kind: :issue)
    CfdiIssueLifecycle.claim(operation.id)
    CfdiIssueLifecycle.confirm(operation.id, response: { "esValido" => true, "uuid" => SecureRandom.uuid, "idComprobante" => 123 })
    expect(page).to have_css("#flash-messages [role=status]", text: I18n.t("flash.cfdi_invoices.issue_confirmed"), wait: 12)
    visit cfdi_invoice_path(invoice)
    expect(page).to have_no_css("#flash-messages [role=status]", text: I18n.t("flash.cfdi_invoices.issue_confirmed"))
  end
end
