require "rails_helper"

RSpec.describe "Tarifas especiales del cliente", type: :system do
  include Warden::Test::Helpers

  before do
    driven_by :selenium, using: :headless_chrome, screen_size: [ 390, 844 ]
    login_as(create(:user, :admin), scope: :user)
  end

  after { page.driver.quit }

  it "mantiene las tarifas cerradas inicialmente y permite abrirlas y cerrarlas" do
    client = create(:client)
    service = ServiceCatalogItem.find_by!(kind: "storage")
    visit client_path(client)

    rate_form = "form[action='#{client_service_rate_path(client, service_catalog_item_id: service.id)}']"
    expect(page).to have_no_css(rate_form)
    find("summary", text: I18n.t("client_service_rates.title")).click
    expect(page).to have_css(rate_form)
    find("summary", text: I18n.t("client_service_rates.title")).click
    expect(page).to have_no_css(rate_form)
  end
end
