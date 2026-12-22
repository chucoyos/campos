require "rails_helper"

RSpec.describe "Filtros de registros de mercancía", type: :system do
  include Warden::Test::Helpers

  before do
    driven_by :selenium, using: :headless_chrome, screen_size: [ 390, 844 ]
    login_as(create(:user, :admin), scope: :user)
  end

  after { page.driver.quit }

  it "agrupa las fechas en la segunda fila de filtros en pantallas amplias" do
    page.driver.browser.manage.window.resize_to(1280, 900)
    visit cargo_manifests_path

    positions = page.evaluate_script(<<~JS)
      ["container", "client_id", "mbl", "status", "from_date", "to_date"].map((id) =>
        document.getElementById(id).getBoundingClientRect().top
      )
    JS
    expect(positions.first(4).uniq.size).to eq(1)
    expect(positions[4]).to eq(positions[5])
    expect(positions[4]).to be > positions[3]
  end

  it "muestra los filtros aplicados y permite abrir un extremo o restablecer el rango" do
    visit cargo_manifests_path
    within('[data-testid="applied-filters"]') do
      expect(page).to have_text(Date.current.prev_month(3).iso8601)
      expect(page).to have_text(Date.current.iso8601)
      find('a[aria-label="Quitar filtro Creación desde"]').click
    end
    expect(page).to have_field("Creación desde", with: "")
    expect(page).to have_field("Creación hasta", with: Date.current.iso8601)
    find('a[aria-label="Limpiar filtros"]').click
    expect(page).to have_field("Creación desde", with: Date.current.prev_month(3).iso8601)
    expect(page).to have_field("Creación hasta", with: Date.current.iso8601)
    expect(page.evaluate_script("document.documentElement.scrollWidth <= document.documentElement.clientWidth")).to be(true)
  end

  it "busca y selecciona un cliente, conserva el filtro al paginar y permite quitarlo" do
    selected_client = create(:client, name: "Almacén Norte")
    other_client = create(:client, name: "Almacén Norte Especial")
    create_list(:cargo_manifest, 12, client: selected_client)
    other_manifest = create(:cargo_manifest, client: other_client)

    visit cargo_manifests_path
    input = find("#client_id")
    input.fill_in(with: "norte")
    expect(page).to have_css("[role='option']", text: /Almacén\s+Norte/)
    input.send_keys(:enter)
    expect(find("#client_id_value", visible: :all).value).to eq(selected_client.id.to_s)
    click_button "Filtrar"
    expect(page).to have_field("Cliente", with: selected_client.name)
    expect(page).to have_css('[data-testid="applied-filters"]', text: selected_client.name)
    expect(page).to have_no_link(href: cargo_manifest_path(other_manifest))
    find('a[rel="next"]').click
    expect(page).to have_css('[data-testid="applied-filters"]', text: selected_client.name)
    expect(page).to have_field("Cliente", with: selected_client.name)
    find('a[aria-label="Quitar filtro Cliente"]').click
    expect(page).to have_link(href: cargo_manifest_path(other_manifest))
  end
end
