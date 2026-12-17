require "rails_helper"

RSpec.describe "Initial cargo capture", type: :request do
  let(:admin) { create(:user, :admin) }
  let(:manifest) { create(:cargo_manifest) }
  let(:packaging) { create(:cargo_packaging) }
  let(:slot) { create(:warehouse_slot) }

  before { sign_in admin }

  it "registers general cargo in its initial location without a receipt or movement" do
    patch start_initial_inventory_cargo_manifest_path(manifest)
    expect(manifest.reload).to be_initial_inventory

    post cargo_manifest_cargo_items_path(manifest), params: {
      cargo_item: { cargo_packaging_id: packaging.id, description: "Rollo", quantity: 1, weight_kg: 500 },
      initial_warehouse_slot_id: slot.id, initial_section: "A", initial_stored_on: "2025-01-02"
    }
    item = manifest.cargo_items.sole
    expect(item).to be_captured
    expect(item.initial_inventory_snapshot.source_date).to eq(Date.new(2025, 1, 2))
    get cargo_manifest_path(manifest)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Ubicación física inicial")
    patch confirm_cargo_manifest_path(manifest)

    expect(manifest.reload).to be_confirmed
    expect(manifest.initial_inventory_completed_at).to be_present
    expect(manifest).not_to be_general_receipt_required
    expect(item.reload).to have_attributes(status: "stored", warehouse_slot: slot, slot_section: "A")
    expect(item.movements).to be_empty
    expect(CargoItem.available_for_dispatch).to include(item)
  end

  it "refuses to confirm when existing items have no initial location" do
    item = create(:cargo_item, cargo_manifest: manifest)
    patch start_initial_inventory_cargo_manifest_path(manifest)
    patch confirm_cargo_manifest_path(manifest)

    expect(manifest.reload).to be_draft
    expect(item.reload).to be_captured
    expect(flash[:alert]).to be_present
  end

  it "does not allow a client to activate initial inventory" do
    sign_out admin
    sign_in create(:user, :cliente, client: manifest.client)
    patch start_initial_inventory_cargo_manifest_path(manifest)
    expect(manifest.reload).not_to be_initial_inventory
  end

  it "rejects a direct spreadsheet import into an initial capture" do
    patch start_initial_inventory_cargo_manifest_path(manifest)
    post import_cargo_manifest_path(manifest)
    expect(manifest.cargo_items).to be_empty
    expect(response).not_to have_http_status(:ok)
  end

  it "registers cargo for an MBL without changing the general receipt workflow" do
    contained = create(:cargo_manifest, :with_container)
    patch start_initial_inventory_cargo_manifest_path(contained)
    post cargo_manifest_cargo_items_path(contained), params: {
      cargo_item: { cargo_packaging_id: packaging.id, description: "Rollo", quantity: 1, weight_kg: 500 },
      initial_warehouse_slot_id: slot.id, initial_section: "B"
    }
    patch confirm_cargo_manifest_path(contained)

    expect(contained.reload).to be_confirmed
    expect(contained.cargo_items.sole).to have_attributes(status: "stored", warehouse_slot: slot, slot_section: "B")
    expect(contained.cargo_items.sole.movements).to be_empty
  end

  it "allows existing captured items to receive distinct initial locations" do
    items = create_list(:cargo_item, 2, cargo_manifest: manifest)
    patch start_initial_inventory_cargo_manifest_path(manifest)
    items.each_with_index do |item, index|
      patch cargo_manifest_cargo_item_path(manifest, item), params: {
        cargo_item: { description: item.description },
        initial_warehouse_slot_id: slot.id, initial_section: index.zero? ? "A" : "B"
      }
      expect(response).to have_http_status(:redirect)
    end
    get cargo_manifest_path(manifest)
    document = Nokogiri::HTML(response.body)
    inputs = document.css('[name="initial_warehouse_slot_id"]')
    expect(inputs.size).to eq(3)
    expect(inputs.map { |input| input["id"] }.uniq.size).to eq(3)
    patch confirm_cargo_manifest_path(manifest)
    expect(items.map { |item| item.reload.slot_section }).to eq(%w[A B])
    expect(items.map { |item| item.initial_inventory_snapshot.source_date }).to all(be_nil)
  end

  it "rejects a future location date without saving the item" do
    patch start_initial_inventory_cargo_manifest_path(manifest)
    expect {
      post cargo_manifest_cargo_items_path(manifest), params: {
        cargo_item: { cargo_packaging_id: packaging.id, description: "Rollo", quantity: 1, weight_kg: 500 },
        initial_warehouse_slot_id: slot.id, initial_section: "A", initial_stored_on: 1.day.from_now.to_date.iso8601
      }
    }.not_to change(CargoItem, :count)
    expect(response).to have_http_status(:unprocessable_content)
  end

  it "does not allow the special storage transition on an ordinary manifest" do
    item = create(:cargo_item, cargo_manifest: manifest)
    manifest.confirm_by!(admin)
    expect { item.store_from_initial_inventory!(slot, "A") }.to raise_error(AASM::InvalidTransition)
    expect(item.reload).to be_captured
  end
end
