require "rails_helper"

RSpec.describe "Selección de MBL para despacho", type: :system do
  include Warden::Test::Helpers

  before do
    driven_by :selenium, using: :headless_chrome, screen_size: [ 390, 844 ]
  end

  after { page.driver.quit }

  def available_mbl(client:, user:, name:, date:, quantity:)
    mbl = create(:master_bl, client: client, number: name, initial_registered_on: date)
    container = create(:container, :with_master_bl, master_bl: mbl)
    manifest = create(:cargo_manifest, client: client, container: container)
    item = create(:cargo_item, cargo_manifest: manifest, cargo_packaging: packaging, quantity: quantity, weight_kg: nil)
    manifest.confirm_by!(user)
    item.store_at!(create(:warehouse_slot), "A", user)
    [ mbl, container ]
  end

  let(:packaging) { create(:cargo_packaging, :box) }

  it "filtra varios MBL, conserva selecciones al ordenar y limpia las preferencias desmarcadas" do
    client = create(:client)
    admin = create(:user, :admin)
    user = create(:user, :cliente, client: client)
    old_mbl, old_container = available_mbl(client: client, user: admin, name: "MBL-ANTIGUO", date: Date.new(2020, 1, 1), quantity: 5)
    new_mbl, new_container = available_mbl(client: client, user: admin, name: "MBL-NUEVO", date: Date.new(2021, 1, 1), quantity: 2)
    request_record = CargoDispatchRequest.create!(client: client, requested_by: user, destination: "Destino")
    login_as(user, scope: :user)

    [ new_cargo_dispatch_request_path, cargo_dispatch_request_path(request_record) ].each do |path|
      visit path
      find("summary", text: "Agregar mercancía").click if path == cargo_dispatch_request_path(request_record)
      within('form[data-controller="cargo-dispatch-request"]') do
        expect(page).to have_no_text(old_container.number)
        check "selected_mbl_ids_#{old_mbl.id}"
        check "selected_mbl_ids_#{new_mbl.id}"
        expect(page).to have_text(old_container.number)
        expect(page).to have_text(new_container.number)
        check "instruction_preferred_container_ids_#{old_container.id}"
        within('[data-cargo-dispatch-request-target="summary"]') do
          expect(page).to have_text(/Caja \(box\) ·\s*5 unidades disponibles/)
          expect(page).to have_text(/Peso conocido disponible:\s*Sin peso registrado/)
          expect(page).to have_text("5 unidades sin peso registrado")
        end
        check "instruction_preferred_container_ids_#{new_container.id}"
        within('[data-cargo-dispatch-request-target="summary"]') do
          expect(page).to have_text(/Caja \(box\) ·\s*7 unidades disponibles/)
          expect(page).to have_text("7 unidades sin peso registrado")
        end
        select "Menor saldo disponible", from: "Ordenar MBL"
        expect(page.all('[data-cargo-dispatch-request-target="mblOption"]').map { |node| node["data-id"].to_i }).to eq([ new_mbl.id, old_mbl.id ])
        expect(page).to have_checked_field("instruction_preferred_container_ids_#{old_container.id}")
        uncheck "selected_mbl_ids_#{old_mbl.id}"
        expect(page).to have_no_text(old_container.number)
        within('[data-cargo-dispatch-request-target="summary"]') do
          expect(page).to have_text(/Caja \(box\) ·\s*2 unidades disponibles/)
        end
        expect(page).to have_text("Se quitaron las preferencias")
        check "selected_mbl_ids_#{old_mbl.id}"
        expect(page).to have_unchecked_field("instruction_preferred_container_ids_#{old_container.id}")
      end
    end
  end

  it "muestra disponibilidad real por contenedor y suma pesos conocidos sin mezclar embalajes" do
    client = create(:client)
    admin = create(:user, :admin)
    user = create(:user, :cliente, client: client)
    mbl, first_container = available_mbl(client: client, user: admin, name: "MBL-PESO", date: Date.new(2020, 1, 1), quantity: 5)
    empty_container = create(:container, :with_master_bl, master_bl: mbl)
    second_container = create(:container, :with_master_bl, master_bl: mbl)
    manifest = create(:cargo_manifest, client: client, container: second_container)
    boxes = create(:cargo_item, cargo_manifest: manifest, cargo_packaging: packaging, quantity: 2, weight_kg: nil)
    roll = create(:cargo_item, cargo_manifest: manifest, weight_kg: 123.456)
    third_container = create(:container, :with_master_bl, master_bl: mbl)
    small_manifest = create(:cargo_manifest, client: client, container: third_container)
    small_roll = create(:cargo_item, cargo_manifest: small_manifest, cargo_packaging: roll.cargo_packaging, weight_kg: 0.001)
    manifest.confirm_by!(admin)
    small_manifest.confirm_by!(admin)
    [ boxes, roll, small_roll ].each { |item| item.store_at!(create(:warehouse_slot), "A", admin) }
    request_record = CargoDispatchRequest.create!(client: client, requested_by: user, destination: "Destino")
    instruction = request_record.instructions.create!(criterion: "quantity", cargo_packaging: packaging, quantity: 2)
    trip = request_record.trips.create!(origin_type: "mbl", created_by: admin)
    first_item = CargoManifest.find_by!(container: first_container).cargo_items.sole
    CargoDispatchReservationService.call(trip: trip, selections: [ { instruction_id: instruction.id, cargo_item_id: first_item.id, quantity: 2 } ])
    login_as(user, scope: :user)

    visit new_cargo_dispatch_request_path
    check "selected_mbl_ids_#{mbl.id}"
    first = find("#instruction_preferred_container_ids_#{first_container.id}").ancestor("label")
    expect(first).to have_text("Caja (box) · 3 unidades disponibles")
    expect(first).to have_text("3 unidades sin peso registrado")
    second = find("#instruction_preferred_container_ids_#{second_container.id}").ancestor("label")
    expect(second).to have_text("Caja (box) · 2 unidades disponibles")
    expect(second).to have_text("Peso conocido disponible: 123,456 kg")
    expect(find("#instruction_preferred_container_ids_#{empty_container.id}").ancestor("label")).to have_text("Sin mercancía disponible")

    check "instruction_preferred_container_ids_#{empty_container.id}"
    within('[data-cargo-dispatch-request-target="summary"]') { expect(page).to have_text("no tienen mercancía disponible") }
    check "instruction_preferred_container_ids_#{first_container.id}"
    check "instruction_preferred_container_ids_#{second_container.id}"
    check "instruction_preferred_container_ids_#{third_container.id}"
    within('[data-cargo-dispatch-request-target="summary"]') do
      expect(page).to have_text(/Caja \(box\) ·\s*5 unidades disponibles/)
      expect(page).to have_text(/Peso conocido disponible:\s*123,457 kg/)
      expect(page).to have_text("5 unidades sin peso registrado")
      expect(page).to have_text(/#{Regexp.escape("#{roll.cargo_packaging.name} (#{roll.cargo_packaging.code})")} ·\s*2 unidades disponibles/)
      expect(page).to have_css('li[data-summary-kind="item"] strong', text: "5 unidades disponibles")
      expect(page).to have_css('li[data-summary-kind="weight"] strong', text: "123,457 kg")
      expect(page).to have_css('li[data-summary-kind="unknown"]', text: "5 unidades sin peso registrado")
      expect(page.evaluate_script(<<~JS)).to be(true)
        (() => {
          const summary = document.querySelector('[data-cargo-dispatch-request-target="summary"]')
          return summary.scrollWidth <= summary.clientWidth
        })()
      JS
    end
    uncheck "instruction_preferred_container_ids_#{second_container.id}"
    uncheck "instruction_preferred_container_ids_#{third_container.id}"
    within('[data-cargo-dispatch-request-target="summary"]') do
      expect(page).to have_text(/Caja \(box\) ·\s*3 unidades disponibles/)
      expect(page).to have_text(/Peso conocido disponible:\s*Sin peso registrado/)
      expect(page).to have_no_text(roll.cargo_packaging.name)
    end
  end

  it "compara el peso con el objetivo sin interpretar como completa una selección con pesos desconocidos" do
    client = create(:client)
    admin = create(:user, :admin)
    user = create(:user, :cliente, client: client)
    mbl = create(:master_bl, client: client)
    known_container = create(:container, :with_master_bl, master_bl: mbl)
    unknown_container = create(:container, :with_master_bl, master_bl: mbl)
    known_manifest = create(:cargo_manifest, client: client, container: known_container)
    unknown_manifest = create(:cargo_manifest, client: client, container: unknown_container)
    roll = create(:cargo_item, cargo_manifest: known_manifest, weight_kg: 100.123)
    boxes = create(:cargo_item, cargo_manifest: unknown_manifest, cargo_packaging: packaging, quantity: 2, weight_kg: nil)
    [ known_manifest, unknown_manifest ].each { |manifest| manifest.confirm_by!(admin) }
    [ roll, boxes ].each { |item| item.store_at!(create(:warehouse_slot), "A", admin) }
    request_record = CargoDispatchRequest.create!(client: client, requested_by: user, destination: "Destino")
    login_as(user, scope: :user)

    [ new_cargo_dispatch_request_path, cargo_dispatch_request_path(request_record) ].each do |path|
      visit path
      find("summary", text: "Agregar mercancía").click if path == cargo_dispatch_request_path(request_record)
      within('form[data-controller="cargo-dispatch-request"]') do
        check "selected_mbl_ids_#{mbl.id}"
        check "instruction_preferred_container_ids_#{known_container.id}"
        select "Peso objetivo", from: "Solicitar por"
        expect(page).to have_no_css('[data-cargo-dispatch-request-target="objectiveStatus"]:not([hidden])')

        fill_in "instruction_weight_kg", with: "100.124"
        expect(page).to have_css('[data-state="below"].bg-amber-50', text: "menor al objetivo")
        fill_in "instruction_weight_kg", with: "100.123"
        expect(page).to have_css('[data-state="equal"].bg-emerald-50', text: "coincide con el objetivo")
        fill_in "instruction_weight_kg", with: "100.122"
        expect(page).to have_css('[data-state="above"].bg-red-50', text: "supera el objetivo")
        fill_in "instruction_weight_kg", with: "1e2"
        expect(page).to have_css('[data-state="above"]')
        fill_in "instruction_weight_kg", with: "100.1234"
        expect(page).to have_no_css('[data-cargo-dispatch-request-target="objectiveStatus"]:not([hidden])')

        fill_in "instruction_weight_kg", with: "100.123"
        check "instruction_preferred_container_ids_#{unknown_container.id}"
        expect(page).to have_css('[data-state="incomplete"]', text: "Comparación incompleta")
        select "Cantidad por embalaje", from: "Solicitar por"
        expect(page).to have_no_css('[data-cargo-dispatch-request-target="objectiveStatus"]:not([hidden])')
        select "Peso objetivo", from: "Solicitar por"
        expect(page).to have_css('[data-state="incomplete"]')
        uncheck "instruction_preferred_container_ids_#{unknown_container.id}"
        expect(page).to have_css('[data-state="equal"]')
        uncheck "selected_mbl_ids_#{mbl.id}"
        expect(page).to have_no_css('[data-cargo-dispatch-request-target="summary"]:not([hidden])')
      end
    end
  end

  it "compara la cantidad solo con el embalaje elegido y actualiza el indicador en ambos formularios" do
    client = create(:client)
    admin = create(:user, :admin)
    user = create(:user, :cliente, client: client)
    mbl = create(:master_bl, client: client)
    boxes_container = create(:container, :with_master_bl, master_bl: mbl)
    other_container = create(:container, :with_master_bl, master_bl: mbl)
    roll_container = create(:container, :with_master_bl, master_bl: mbl)
    empty_container = create(:container, :with_master_bl, master_bl: mbl)
    other_packaging = create(:cargo_packaging, :box, name: packaging.name, code: "otra_caja")
    items = [
      [ boxes_container, packaging, 3, nil ],
      [ other_container, other_packaging, 2, nil ],
      [ roll_container, create(:cargo_packaging), 1, 100 ]
    ].map do |container, cargo_packaging, quantity, weight|
      manifest = create(:cargo_manifest, client: client, container: container)
      item = create(:cargo_item, cargo_manifest: manifest, cargo_packaging: cargo_packaging, quantity: quantity, weight_kg: weight)
      manifest.confirm_by!(admin)
      item.store_at!(create(:warehouse_slot), "A", admin)
      item
    end
    request_record = CargoDispatchRequest.create!(client: client, requested_by: user, destination: "Destino")
    login_as(user, scope: :user)

    [ new_cargo_dispatch_request_path, cargo_dispatch_request_path(request_record) ].each do |path|
      visit path
      find("summary", text: "Agregar mercancía").click if path == cargo_dispatch_request_path(request_record)
      within('form[data-controller="cargo-dispatch-request"]') do
        check "selected_mbl_ids_#{mbl.id}"
        find("#instruction_cargo_packaging_id option[value='#{packaging.id}']").select_option
        fill_in "instruction_quantity", with: "3"
        expect(page).to have_no_css('[data-cargo-dispatch-request-target="objectiveStatus"]:not([hidden])')
        check "instruction_preferred_container_ids_#{empty_container.id}"
        expect(page).to have_css('[data-state="below"].bg-amber-50', text: "menor al objetivo")
        check "instruction_preferred_container_ids_#{boxes_container.id}"
        expect(page).to have_css('[data-state="equal"].bg-emerald-50', text: "coincide con el objetivo")
        find("#instruction_cargo_packaging_id option[value='']").select_option
        expect(page).to have_no_css('[data-cargo-dispatch-request-target="objectiveStatus"]:not([hidden])')
        find("#instruction_cargo_packaging_id option[value='#{packaging.id}']").select_option
        expect(page).to have_css('[data-state="equal"]')
        check "instruction_preferred_container_ids_#{other_container.id}"
        check "instruction_preferred_container_ids_#{roll_container.id}"
        expect(page).to have_css('[data-state="equal"]')
        fill_in "instruction_quantity", with: "2"
        expect(page).to have_css('[data-state="above"].bg-red-50', text: "supera el objetivo")
        fill_in "instruction_quantity", with: "4"
        expect(page).to have_css('[data-state="below"]')
        fill_in "instruction_quantity", with: "1.5"
        expect(page).to have_no_css('[data-cargo-dispatch-request-target="objectiveStatus"]:not([hidden])')
        fill_in "instruction_quantity", with: "0"
        expect(page).to have_no_css('[data-cargo-dispatch-request-target="objectiveStatus"]:not([hidden])')
        fill_in "instruction_quantity", with: ""
        expect(page).to have_no_css('[data-cargo-dispatch-request-target="objectiveStatus"]:not([hidden])')
        fill_in "instruction_quantity", with: "1e0"
        expect(page).to have_css('[data-state="above"]')
        fill_in "instruction_quantity", with: "2"
        find("#instruction_cargo_packaging_id option[value='#{other_packaging.id}']").select_option
        expect(page).to have_css('[data-state="equal"]')
        find("#instruction_cargo_packaging_id option[value='#{items.last.cargo_packaging_id}']").select_option
        expect(page).to have_css('[data-state="below"]')
        select "Peso objetivo", from: "Solicitar por"
        fill_in "instruction_weight_kg", with: "100"
        expect(page).to have_css('[data-state="incomplete"]', text: "Comparación incompleta")
        select "Cantidad por embalaje", from: "Solicitar por"
        expect(page).to have_css('[data-state="below"]')
        uncheck "selected_mbl_ids_#{mbl.id}"
        expect(page).to have_no_css('[data-cargo-dispatch-request-target="summary"]:not([hidden])')
      end
    end
  end

  it "carga únicamente los MBL del cliente elegido por administración" do
    admin = create(:user, :admin)
    first = create(:client, name: "Cliente Norte")
    second = create(:client, name: "Cliente Sur")
    first_mbl, first_container = available_mbl(client: first, user: admin, name: "MBL-NORTE", date: Date.new(2020, 1, 1), quantity: 3)
    available_mbl(client: second, user: admin, name: "MBL-SUR", date: Date.new(2020, 1, 1), quantity: 2)
    login_as(admin, scope: :user)

    visit new_cargo_dispatch_request_path
    find("#cargo_dispatch_request_client_id").fill_in(with: first.name)
    find("#cargo_dispatch_request_client_id").send_keys(:enter)
    expect(page).to have_text("MBL-NORTE")
    expect(page).to have_no_text("MBL-SUR")
    check "selected_mbl_ids_#{first_mbl.id}"
    check "instruction_preferred_container_ids_#{first_container.id}"
    expect(page).to have_text("Caja (box) · 3 unidades disponibles")
    find("#cargo_dispatch_request_client_id").fill_in(with: second.name)
    find("#cargo_dispatch_request_client_id").send_keys(:enter)
    expect(page).to have_text("MBL-SUR")
    expect(page).to have_no_text("MBL-NORTE")
    expect(page).to have_no_css('[data-cargo-dispatch-request-target="summary"]:not([hidden])')
    find('button[data-autocomplete-target="clear"]').click
    expect(page).to have_no_text("MBL-SUR")
  end
end
