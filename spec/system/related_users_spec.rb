require "rails_helper"

RSpec.describe "Vinculación de usuarios", type: :system do
  include Warden::Test::Helpers

  before do
    driven_by :selenium, using: :headless_chrome, screen_size: [ 390, 844 ]
    login_as(create(:user, :admin), scope: :user)
  end

  after { page.driver.quit }

  it "muestra la afiliación existente y permite cancelar o confirmar el usuario seleccionado" do
    client = create(:client, name: "Cliente Norte")
    carrier = create(:carrier, name: "Transportes Sur")
    dual_user = create(:user, :transporte, carrier: carrier)
    other_user = create(:user, :cliente)
    visit client_path(client)

    expect(page).to have_text(I18n.t("shared.related_users.link_warning"))
    expect(page).to have_text(I18n.t("shared.related_users.charges_role_hint"))
    select dual_user.email, from: I18n.t("shared.related_users.link_prompt")
    click_button I18n.t("shared.related_users.link")
    within("dialog[open]") do
      expect(page).to have_text(dual_user.email)
      expect(page).to have_text("Cliente: Cliente Norte")
      expect(page).to have_text("Transportista: Transportes Sur")
      expect(find("button[data-role='cancel']").native.css_value("cursor")).to eq("pointer")
      expect(find("button[data-role='confirm']").native.css_value("cursor")).to eq("pointer")
      click_button I18n.t("shared.confirm_dialog.cancel")
    end
    expect(dual_user.reload.client_id).to be_nil

    select other_user.email, from: I18n.t("shared.related_users.link_prompt")
    click_button I18n.t("shared.related_users.link")
    within("dialog[open]") do
      expect(page).to have_text(other_user.email)
      expect(page).to have_text("Otra afiliación: Ninguna")
      expect(page).to have_no_text(dual_user.email)
      click_button I18n.t("shared.confirm_dialog.confirm")
    end
    expect(page).to have_text(I18n.t("shared.related_users.linked", email: other_user.email))
    expect(other_user.reload.client).to eq(client)
  end

  it "muestra el cliente existente al vincular a un transportista" do
    client = create(:client, name: "Cliente Norte")
    carrier = create(:carrier, name: "Transportes Sur")
    user = create(:user, :cliente, client: client)
    visit carrier_path(carrier)

    select user.email, from: I18n.t("shared.related_users.link_prompt")
    click_button I18n.t("shared.related_users.link")
    within("dialog[open]") do
      expect(page).to have_text(user.email)
      expect(page).to have_text("Transportista: Transportes Sur")
      expect(page).to have_text("Cliente: Cliente Norte")
      click_button I18n.t("shared.confirm_dialog.confirm")
    end
    expect(page).to have_text(I18n.t("shared.related_users.linked", email: user.email))
    expect(user.reload.carrier).to eq(carrier)
  end
end
