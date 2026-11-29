require "rails_helper"

RSpec.describe "Perfil fiscal de clientes", type: :request do
  let(:client) { create(:client) }
  let(:admin) { create(:user, :admin) }
  let(:attributes) { attributes_for(:client_fiscal_profile) }

  before { sign_in admin }

  it "presenta un perfil opcional y preselecciona México sin seleccionar claves fiscales" do
    get client_path(client)
    expect(response.body).to include(I18n.t("client_fiscal_profiles.empty"))
    get new_client_fiscal_profile_path(client)
    page = Nokogiri::HTML(response.body)
    expect(page.at_css('select[name="client_fiscal_profile[country_code]"] option[selected]')["value"]).to eq("MEX")
    %w[tax_regime_code cfdi_use_code payment_form_code payment_method_code].each do |attribute|
      select = page.at_css("select[name='client_fiscal_profile[#{attribute}]']")
      expect((select.at_css("option[selected]") || select.at_css("option"))["value"]).to eq("")
      codes = select.css("option").map { |option| option["value"] }.reject(&:empty?)
      expect(codes).to eq(codes.sort)
    end
    expect(page.at_css('select[name="client_fiscal_profile[country_code]"] option[value="USA"]')).to be_present
    expect(page.at_css('select[name="client_fiscal_profile[state]"] option[value="VER"]')).to be_present
    expect(response.body).not_to include("translation missing", "translation_missing")
  end

  it "crea y actualiza el perfil y muestra los datos en el detalle" do
    post client_fiscal_profile_path(client), params: { client_fiscal_profile: attributes }
    expect(response).to redirect_to(client_path(client))
    expect(client.reload.client_fiscal_profile.postal_code).to eq("01234")
    get client_path(client)
    expect(response.body).to include("ABC010101AA1", "601 — General de Ley Personas Morales")
    patch client_fiscal_profile_path(client), params: { client_fiscal_profile: { payment_method_code: "PPD", payment_form_code: "03" } }
    expect(client.reload.client_fiscal_profile.payment_form_code).to eq("99")
    get edit_client_fiscal_profile_path(client)
    expect(response.body).to include("99 — Por definir")
  end

  it "identifica los campos obligatorios y opcionales y coloca el correo al final del domicilio" do
    get new_client_fiscal_profile_path(client)
    page = Nokogiri::HTML(response.body)
    required = %w[rfc legal_name tax_regime_code cfdi_use_code payment_method_code payment_form_code country_code postal_code email]
    optional = %w[municipality street neighborhood exterior_number interior_number]
    required.each do |attribute|
      field = page.at_css("[name='client_fiscal_profile[#{attribute}]']")
      expect(field["required"]).to be_present
      expect(page.at_css("label[for='#{field['id']}']").text).to include("Obligatorio")
    end
    optional.each do |attribute|
      field = page.at_css("[name='client_fiscal_profile[#{attribute}]']")
      expect(field["required"]).to be_nil
      expect(page.at_css("label[for='#{field['id']}']").text).to include("Opcional")
    end
    expect(page.at_css("#fiscal-state-mexican")["required"]).to be_present
    expect(page.at_css('label[for="fiscal-state-mexican"]').text).to include("Obligatorio")
    address_fields = page.css("section")[1].css("[name^='client_fiscal_profile']").reject { |field| field["disabled"] }
    expect(address_fields.map { |field| field["name"] }).to eq(
      %w[country_code state postal_code municipality street neighborhood exterior_number interior_number email]
        .map { |attribute| "client_fiscal_profile[#{attribute}]" }
    )
  end

  it "rechaza información incompleta y un segundo perfil sin reemplazar el existente" do
    post client_fiscal_profile_path(client), params: { client_fiscal_profile: attributes.merge(email: "") }
    expect(response).to have_http_status(:unprocessable_content)
    expect(client.reload.client_fiscal_profile).to be_nil
    profile = create(:client_fiscal_profile, client: client)
    post client_fiscal_profile_path(client), params: { client_fiscal_profile: attributes.merge(legal_name: "Otra") }
    expect(response).to have_http_status(:unprocessable_content)
    expect(profile.reload.legal_name).to eq("Empresa Ejemplo")
    expect(client.reload.client_fiscal_profile.id).to eq(profile.id)
  end

  it "conserva un domicilio extranjero en la edición y no modifica otros clientes" do
    profile = create(:client_fiscal_profile, client: client, country_code: "USA", state: "California", postal_code: "90210-1234")
    other = create(:client_fiscal_profile)
    get edit_client_fiscal_profile_path(client)
    page = Nokogiri::HTML(response.body)
    expect(page.at_css('select[name="client_fiscal_profile[country_code]"] option[selected]')["value"]).to eq("USA")
    expect(page.at_css('input[name="client_fiscal_profile[state]"]')["value"]).to eq("California")
    patch client_fiscal_profile_path(client), params: { client_fiscal_profile: { legal_name: "Nuevo nombre" } }
    expect(profile.reload.legal_name).to eq("Nuevo nombre")
    expect(other.reload.legal_name).to eq("Empresa Ejemplo")
  end

  it "deniega consulta y modificación a usuarios no administradores" do
    create(:client_fiscal_profile, client: client)
    sign_in create(:user, :cliente, client: client)
    get edit_client_fiscal_profile_path(client)
    expect(response).not_to have_http_status(:ok)
    sign_in create(:user, :seguridad)
    patch client_fiscal_profile_path(client), params: { client_fiscal_profile: { legal_name: "Alterado" } }
    expect(client.reload.client_fiscal_profile.legal_name).to eq("Empresa Ejemplo")
  end
end
