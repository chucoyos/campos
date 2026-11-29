require "rails_helper"

RSpec.describe "Captura de perfil fiscal", type: :system do
  include Warden::Test::Helpers

  before do
    driven_by :selenium, using: :headless_chrome, screen_size: [ 390, 844 ]
    login_as(create(:user, :admin), scope: :user)
  end

  after { page.driver.quit }

  it "mantiene los campos accesibles y sin desbordamiento en móvil y escritorio" do
    page.driver.browser.execute_cdp("Network.enable")
    page.driver.browser.execute_cdp("Network.setBlockedURLs", urls: [ "*fonts.googleapis.com*", "*fonts.gstatic.com*" ])
    visit new_client_fiscal_profile_path(create(:client))

    [ [ 390, 844 ], [ 1366, 768 ] ].each do |width, height|
      page.driver.browser.manage.window.resize_to(width, height)
      expect(page.evaluate_script("document.documentElement.scrollWidth <= document.documentElement.clientWidth")).to be(true)
      all("form[data-controller='fiscal-profile'] input:not([type=hidden]), form[data-controller='fiscal-profile'] select").each do |field|
        expect(field.native.rect.height).to be >= 48
      end
    end
  end

  it "impide enviar el formulario mientras falten campos obligatorios" do
    client = create(:client)
    visit new_client_fiscal_profile_path(client)
    click_button "Guardar"

    expect(page).to have_current_path(new_client_fiscal_profile_path(client))
    expect(page.evaluate_script("document.querySelector('[name=\"client_fiscal_profile[rfc]\"]').validity.valueMissing")).to be(true)
    expect(client.reload.client_fiscal_profile).to be_nil
  end

  it "captura domicilio extranjero y aplica PPD con forma 99" do
    client = create(:client)
    visit new_client_fiscal_profile_path(client)
    fill_in "RFC", with: "ABC010101AA1"
    fill_in "Razón social", with: "Empresa Ejemplo"
    select "601 — General de Ley Personas Morales", from: "Régimen fiscal"
    select "G03 — Gastos en general", from: "Uso CFDI"
    select "PPD — Pago en parcialidades o diferido", from: "Método de pago"
    expect(page).to have_select("Forma de pago", selected: "99 — Por definir", disabled: true)
    select "USA — Estados Unidos", from: "País"
    expect(page.find("#fiscal-state-foreign")["required"]).to eq("true")
    fill_in "Estado", with: "California"
    fill_in "Código postal", with: "90210-1234"
    fill_in "Correo electrónico", with: "facturacion@example.com"
    click_button "Guardar"

    expect(page).to have_text("Perfil fiscal guardado.")
    expect(client.reload.client_fiscal_profile.attributes).to include(
      "country_code" => "USA", "state" => "California", "payment_form_code" => "99"
    )
  end
end
