require "rails_helper"

RSpec.describe "Selector con búsqueda de ubicación", type: :system do
  include Warden::Test::Helpers

  before do
    driven_by :selenium, using: :headless_chrome, screen_size: [ 390, 844 ]
    login_as(create(:user, :admin), scope: :user)
  end

  after { page.driver.quit }

  let(:container_manifest) do
    client = create(:client)
    container = create(:container, :with_master_bl, master_bl: create(:master_bl, client: client))
    create(:cargo_manifest, client: client, container: container)
  end

  it "limita las coincidencias a 6 y permite elegir con Enter" do
    block = create(:yard_block, bays: 20, rows: 1, levels: 1)
    (1..15).each { |bay| create(:yard_slot, yard_block: block, bay: bay, row: "A", level: 1) }
    target = YardSlot.enabled.order(:code).detect { |slot| slot.code.end_with?("-15-A-1") || slot.code.include?("15") }
    visit new_container_path(initial_inventory: "1")

    input = find("#initial_yard_slot_id")
    input.click
    expect(page).to have_css("[role='option']", count: 6)

    input.fill_in(with: target.code)
    expect(page).to have_css("[role='option']", text: target.code)
    input.send_keys(:enter)
    expect(find("#initial_yard_slot_id_value", visible: :all).value).to eq(target.id.to_s)
  end

  it "busca mercancía del contenedor y permite ubicarla desde móvil" do
    slot = create(:warehouse_slot)
    manifest = container_manifest
    item = create(:cargo_item, cargo_manifest: manifest, description: "Mercancía identificable")
    manifest.update_columns(status: "confirmed", confirmed_at: Time.current)
    visit warehouse_slot_path(slot)

    input = find("#cargo_item_container")
    input.fill_in(with: "identificable")
    expect(page).to have_css("[role='option']", text: item.identifier_label)
    input.send_keys(:enter)
    expect(find("#cargo_item_container_value", visible: :all).value).to eq(item.id.to_s)
    within(input.find(:xpath, "ancestor::form")) { click_button "Ubicar" }
    expect(page).to have_text("Mercancía identificable")
    expect(item.reload).to have_attributes(warehouse_slot: slot, status: "stored")
  end

  it "alinea los controles y mantiene la ayuda debajo en escritorio y móvil" do
    slot = create(:warehouse_slot)
    manifest = container_manifest
    create(:cargo_item, cargo_manifest: manifest)
    manifest.update_columns(status: "confirmed", confirmed_at: Time.current)
    general = create(:cargo_item, cargo_manifest: create(:cargo_manifest, :legacy_general))
    general.cargo_manifest.update_columns(status: "confirmed", confirmed_at: Time.current)

    page.driver.browser.manage.window.resize_to(768, 900)
    visit warehouse_slot_path(slot)
    %w[container other].each do |kind|
      input = find("#cargo_item_#{kind}")
      form = input.find(:xpath, "ancestor::form")
      select = form.find("select")
      button = form.find("button[type=submit]")
      hint = form.find("p", text: "Escribe al menos")
      bottom = ->(element) { page.evaluate_script("arguments[0].getBoundingClientRect().bottom", element) }
      top = ->(element) { page.evaluate_script("arguments[0].getBoundingClientRect().top", element) }

      expect(bottom.call(input)).to be_within(1).of(bottom.call(select))
      expect(bottom.call(input)).to be_within(1).of(bottom.call(button))
      expect(top.call(hint)).to be >= bottom.call(input)
    end

    page.driver.browser.manage.window.resize_to(390, 844)
    input = find("#cargo_item_container")
    form = input.find(:xpath, "ancestor::form")
    positions = page.evaluate_script(<<~JS, input, form.find("p", text: "Escribe al menos"), form.find("select"))
      Array.from(arguments, element => element.getBoundingClientRect().top)
    JS
    expect(positions).to eq(positions.sort)
  end

  it "descarta respuestas antiguas y muestra errores de búsqueda" do
    slot = create(:warehouse_slot)
    manifest = container_manifest
    create(:cargo_item, cargo_manifest: manifest)
    manifest.update_columns(status: "confirmed", confirmed_at: Time.current)
    visit warehouse_slot_path(slot)
    page.execute_script(<<~JS)
      window.fetch = (url) => new Promise((resolve, reject) => {
        const query = new URL(url).searchParams.get("q")
        setTimeout(() => {
          if (query === "fallo") reject(new Error("error"))
          else resolve({ ok: true, redirected: false, json: async () => [{ label: query, value: query }] })
        }, query === "antigua" ? 600 : 20)
      })
    JS

    input = find("#cargo_item_container")
    input.fill_in(with: "antigua")
    sleep 0.3
    input.fill_in(with: "nueva")
    expect(page).to have_css("[role='option']", text: "nueva")
    sleep 0.5
    expect(page).to have_no_css("[role='option']", text: "antigua")
    input.fill_in(with: "fallo")
    expect(page).to have_css("[role='alert']", text: "No se pudo buscar mercancía")

    input.fill_in(with: "antigua")
    sleep 0.3
    find("h1").click
    sleep 0.6
    expect(page).to have_css("#cargo_item_container[aria-expanded='false']")
    expect(page).to have_no_css("[role='option']", text: "antigua")
  end
end
