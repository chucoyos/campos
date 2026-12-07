require "rails_helper"

RSpec.describe "Captura de proformas", type: :system do
  include Warden::Test::Helpers

  before do
    driven_by :selenium, using: :headless_chrome, screen_size: [ 390, 844 ]
    @admin = create(:user, :admin)
    login_as(@admin, scope: :user)
  end

  after { page.driver.quit }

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
