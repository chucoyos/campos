require "rails_helper"

RSpec.describe "Warehouse", type: :request do
  let!(:slot) { create(:warehouse_slot, number: 3) }
  let(:item) do
    create(:cargo_item, cargo_manifest: create(:cargo_manifest, :legacy_general), description: "Rollo ubicable").tap do |line|
      line.cargo_manifest.update_columns(status: "confirmed", confirmed_at: Time.current)
    end
  end
  let(:container_manifest) do
    client = create(:client)
    container = create(:container, :with_master_bl, master_bl: create(:master_bl, client: client))
    create(:cargo_manifest, client: client, container: container)
  end

  context "as a forklift operator" do
    before { sign_in create(:user, :montacargas) }

    it "shows the map, labels and a slot" do
      get warehouse_path
      expect(response.body).to include("N1-03")

      get warehouse_labels_path
      expect(response).to have_http_status(:ok)

      get warehouse_slot_path(slot)
      expect(response.body).to include("Subdivisión A")
    end

    it "shows a slot with stored lines and lines located elsewhere" do
      other_slot = create(:warehouse_slot, number: 4)
      item.store_at!(other_slot, "A", nil)
      second = create(:cargo_item, cargo_manifest: create(:cargo_manifest, :legacy_general), description: "Rollo otro").tap do |line|
        line.cargo_manifest.update_columns(status: "confirmed", confirmed_at: Time.current)
        line.store_at!(other_slot, "B", nil)
      end
      here = create(:cargo_item, cargo_manifest: create(:cargo_manifest, :legacy_general), description: "Rollo aquí").tap do |line|
        line.cargo_manifest.update_columns(status: "confirmed", confirmed_at: Time.current)
        line.store_at!(slot, "B", nil)
      end

      get warehouse_slot_path(slot)
      expect(response.body).to include(here.description)
      get movable_items_warehouse_slot_path(slot), params: { kind: "other", q: "Rollo" }
      labels = response.parsed_body.pluck("label")
      expect(labels.join).to include(item.location_label, second.location_label)
      expect(labels.join).not_to include(here.identifier_label)
    end

    it "shows only the remaining physical quantity and frees the slot when a line is fully loaded" do
      admin = create(:user, :admin)
      security = create(:user, :seguridad)
      operator = create(:user, :montacargas)
      packaging = create(:cargo_packaging, :box)
      client = create(:client, container_color: "#16a34a")
      manifest = create(:cargo_manifest, :legacy_general, client: client)
      line = create(:cargo_item, cargo_manifest: manifest, cargo_packaging: packaging, quantity: 10, weight_kg: nil,
        description: "Cajas para despacho")
      manifest.confirm_by!(admin)
      line.store_at!(slot, "A", admin)
      request_record = CargoDispatchRequest.create!(client: manifest.client, requested_by: admin, destination: "Destino")
      instruction = request_record.instructions.create!(criterion: "quantity", cargo_packaging: packaging, quantity: 10)
      trip = request_record.trips.create!(origin_type: "general", transport_mode: "customer", transport_name: "Propio", created_by: admin)
      CargoDispatchReservationService.call(trip: trip, selections: [ { cargo_item_id: line.id, instruction_id: instruction.id, quantity: 4 } ])

      sign_in admin
      get warehouse_slot_path(slot)
      expect(response.body).to include("10 unidades en bodega")

      [ [ trip, 4 ], [ nil, 6 ] ].each do |dispatch_trip, quantity|
        unless dispatch_trip
          dispatch_trip = request_record.trips.create!(origin_type: "general", transport_mode: "customer",
            transport_name: "Propio", created_by: admin)
          CargoDispatchReservationService.call(trip: dispatch_trip, selections: [
            { cargo_item_id: line.id, instruction_id: instruction.id, quantity: quantity }
          ])
        end
        dispatch_trip.prepare!
        pass = dispatch_trip.passes.create!(requested_by: admin, operator_name: "Operador", plate: "ABC123", unit_type: "caja_seca")
        CargoDispatchOperationService.enter!(pass: pass, user: security)
        CargoDispatchOperationService.report!(trip: dispatch_trip, allocation: dispatch_trip.allocations.last, quantity: quantity, user: operator)
        CargoDispatchOperationService.confirm!(trip: dispatch_trip, user: admin)

        get warehouse_slot_path(slot)
        if dispatch_trip == trip
          expect(response.body).to include("6 unidades en bodega")
          expect(response.body).not_to include("10 unidades en bodega")
          map_slot = warehouse_map_slot
          expect(map_slot.dig("sections", "A")).to eq(1)
          expect(map_slot["items"]).to eq(1)
          expect(map_slot["color"]).to eq("#16a34a")
          expect(map_slot["clients"]).to eq([ client.name ])
        else
          expect(response.body).not_to include(line.description)
          expect(response.body).to include("Sin mercancía.")
          map_slot = warehouse_map_slot
          expect(map_slot.dig("sections", "A")).to eq(0)
          expect(map_slot["items"]).to eq(0)
          expect(map_slot["color"]).to be_nil
          expect(map_slot["clients"]).to be_empty
        end
      end

      expect(line.reload).to have_attributes(quantity: 10, status: "dispatched", warehouse_slot_id: nil)
    end

    it "stores a line in a section of the slot" do
      patch store_warehouse_slot_path(slot), params: { cargo_item_id: item.id, section: "B" }

      expect(response).to redirect_to(warehouse_slot_path(slot))
      expect(item.reload).to have_attributes(warehouse_slot: slot, slot_section: "B", status: "stored")
    end

    it "does not store lines of a draft capture" do
      draft = create(:cargo_item)

      patch store_warehouse_slot_path(slot), params: { cargo_item_id: draft.id, section: "A" }

      expect(response).to have_http_status(:not_found)
      expect(draft.reload).to be_captured
    end

    it "shows an error for an invalid section" do
      patch store_warehouse_slot_path(slot), params: { cargo_item_id: item.id, section: "Z" }

      expect(response).to have_http_status(:unprocessable_content)
      expect(item.reload).to be_captured
      document = Nokogiri::HTML(response.body)
      expect(document.at_css("#cargo_item_other_value")["value"]).to eq(item.id.to_s)
      expect(document.at_css("#cargo_item_other")["value"]).to include(item.identifier_label)
    end

    it "keeps the selected general cargo when its receipt is not ready" do
      pending = create(:cargo_item, description: "Mercancía sin recibir")
      pending.cargo_manifest.update_columns(status: "confirmed", confirmed_at: Time.current)

      patch store_warehouse_slot_path(slot), params: { cargo_item_id: pending.id, section: "B" }

      expect(response).to have_http_status(:unprocessable_content)
      expect(pending.reload).to be_captured
      document = Nokogiri::HTML(response.body)
      expect(document.at_css("#cargo_item_other_value")["value"]).to eq(pending.id.to_s)
      expect(document.at_css("#section_other option[selected]")["value"]).to eq("B")
    end

    it "searches confirmed container cargo and separates general cargo and relocations" do
      manifest = container_manifest
      container_item = create(:cargo_item, cargo_manifest: manifest, description: "Mercancía especial")
      relocated = create(:cargo_item, cargo_manifest: manifest, description: "Mercancía reubicada")
      draft = create(:cargo_item, description: "Mercancía borrador")
      manifest.update_columns(status: "confirmed", confirmed_at: Time.current)
      relocated.store_at!(create(:warehouse_slot, number: 4), "A", nil)
      general = item

      get movable_items_warehouse_slot_path(slot), params: { kind: "container", q: "Mercancía" }
      expect(response.parsed_body.pluck("value")).to contain_exactly(container_item.id.to_s)

      get movable_items_warehouse_slot_path(slot), params: { kind: "other", q: "Mercancía" }
      expect(response.parsed_body.pluck("value")).to contain_exactly(relocated.id.to_s)
      expect(response.parsed_body.pluck("value")).not_to include(draft.id.to_s)

      get movable_items_warehouse_slot_path(slot), params: { kind: "other", q: general.description }
      expect(response.parsed_body.pluck("value")).to include(general.id.to_s)
      get movable_items_warehouse_slot_path(slot), params: { kind: "container", q: "##{container_item.id}" }
      expect(response.parsed_body.pluck("value")).to contain_exactly(container_item.id.to_s)
      get movable_items_warehouse_slot_path(slot), params: { kind: "container", q: manifest.container.number }
      expect(response.parsed_body.pluck("value")).to contain_exactly(container_item.id.to_s)
      get movable_items_warehouse_slot_path(slot), params: { kind: "invalid", q: "" }
      expect(response).to have_http_status(:bad_request)
    end

    it "searches beyond the first 200 eligible items" do
      manifest = container_manifest
      packaging = create(:cargo_packaging)
      create_list(:cargo_item, 201, cargo_manifest: manifest, cargo_packaging: packaging, description: "Carga común")
      target = create(:cargo_item, cargo_manifest: manifest, cargo_packaging: packaging, description: "Hallazgo especial")
      manifest.update_columns(status: "confirmed", confirmed_at: Time.current)

      get movable_items_warehouse_slot_path(slot), params: { kind: "container", q: "Hallazgo" }
      expect(response.parsed_body.pluck("value")).to contain_exactly(target.id.to_s)
      get movable_items_warehouse_slot_path(slot), params: { kind: "container", q: "Carga común" }
      expect(response.parsed_body.length).to eq(20)
    end

    def warehouse_map_slot
      get warehouse_path
      document = Nokogiri::HTML(response.body)
      bays = JSON.parse(document.at_css("[data-warehouse-map-bays-value]")["data-warehouse-map-bays-value"])
      bays.flat_map { |bay| bay.fetch("slots") }.find { |map_slot| map_slot.fetch("code") == slot.code }
    end
  end

  it "denies clients" do
    sign_in create(:user, :cliente, client: create(:client))
    get warehouse_path
    expect(response).not_to have_http_status(:ok)
  end

  it "lets security view but not store" do
    sign_in create(:user, :seguridad)
    get warehouse_slot_path(slot)
    expect(response).to have_http_status(:ok)
    expect(response.body).not_to include("Ubicar mercancía aquí")

    patch store_warehouse_slot_path(slot), params: { cargo_item_id: item.id, section: "A" }
    expect(item.reload).to be_captured

    get movable_items_warehouse_slot_path(slot), params: { kind: "other", q: "Rollo" }
    expect(response).not_to have_http_status(:ok)
  end
end

RSpec.describe "Warehouse map data", type: :request do
  it "incluye el color del cliente solo cuando la ubicación guarda mercancía de un único cliente" do
    sign_in create(:user, :admin)
    item = create(:cargo_item)
    slot = create(:warehouse_slot, number: 4)
    item.cargo_manifest.client.update!(container_color: "#16a34a")
    item.update_columns(warehouse_slot_id: slot.id, slot_section: "A", status: "stored")

    get warehouse_path
    expect(response.body).to include("&quot;color&quot;:&quot;#16a34a&quot;")

    other = create(:cargo_item)
    other.update_columns(warehouse_slot_id: slot.id, slot_section: "B", status: "stored")
    get warehouse_path
    expect(response.body).not_to include("&quot;color&quot;:&quot;#16a34a&quot;")
  end

  it "embeds the map with sections and the free space of bay 1" do
    WarehouseCatalog.new.call
    sign_in create(:user, :admin)

    get warehouse_path

    expect(response.body).to include("data-controller=\"warehouse-map\"", "free_space_after&quot;:4")
    expect(response.body).not_to include("N1-08")
  end
end

RSpec.describe "Stored item location", type: :request do
  it "shows the location in the manifest detail" do
    slot = create(:warehouse_slot, number: 5)
    item = create(:cargo_item, cargo_manifest: create(:cargo_manifest, :legacy_general))
    item.cargo_manifest.update_columns(status: "confirmed", confirmed_at: Time.current)
    item.reload.store_at!(slot, "C", create(:user, :montacargas))
    sign_in create(:user, :admin)

    get cargo_manifest_path(item.cargo_manifest)

    expect(response.body).to include("N1-05 · C")
  end
end
