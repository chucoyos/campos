require "rails_helper"

RSpec.describe "Initial container capture", type: :request do
  let(:client) { create(:client) }
  let(:slot) { create(:yard_slot) }

  before { sign_in create(:user, :admin) }

  it "records a standalone container and its audited storage date without movements" do
    post containers_path, params: {
      container: { number: "ABCD1234567", size: 20, container_type: "standard", category: "imp", client_id: client.id, status: "lleno", imo: "1" },
      initial_inventory: "1", initial_status: "lleno", initial_yard_slot_id: slot.id, initial_received_on: "2025-01-02"
    }

    container = Container.find_by!(number: "ABCD1234567")
    expect(container).to be_imo
    expect(container.current_yard_slot).to eq(slot)
    expect(container.yard_storage_start_override.started_on).to eq(Date.new(2025, 1, 2))
    expect(InitialInventorySnapshot.find_by!(record: container).source_date).to eq(Date.new(2025, 1, 2))
    expect(container.movements).to be_empty
  end

  it "does not place a container over an occupied position" do
    create(:container, client: client, current_yard_slot: slot)
    expect {
      post containers_path, params: {
        container: { number: "ABCD1234567", size: 20, container_type: "standard", category: "imp", client_id: client.id, status: "lleno" },
        initial_inventory: "1", initial_status: "lleno", initial_yard_slot_id: slot.id
      }
    }.not_to change(Container, :count)
    expect(response).to have_http_status(:unprocessable_content)
  end

  it "places an MBL container in DESYCON without starting a deconsolidation" do
    block = create(:yard_block, code: "1CFS")
    destination = create(:yard_slot, yard_block: block)
    master_bl = create(:master_bl, client: client)
    post containers_path, params: {
      container: { number: "ABCD1234567", size: 20, container_type: "standard", category: "imp", master_bl_id: master_bl.id },
      initial_inventory: "1", initial_status: "lleno", initial_yard_slot_id: destination.id
    }

    container = Container.find_by!(number: "ABCD1234567")
    expect(container.current_yard_slot).to eq(destination)
    expect(container).to be_lleno
    expect(container.deconsolidation_record).to be_nil
    expect(container.movements).to be_empty
  end

  it "rejects a 40-foot container if its companion position is occupied" do
    block = create(:yard_block)
    anchor = create(:yard_slot, yard_block: block, bay: 1)
    companion = create(:yard_slot, yard_block: block, bay: 2)
    create(:container, client: client, current_yard_slot: companion)

    expect {
      post containers_path, params: {
        container: { number: "ABCD1234567", size: 40, container_type: "standard", category: "imp", client_id: client.id, status: "lleno" },
        initial_inventory: "1", initial_status: "lleno", initial_yard_slot_id: anchor.id
      }
    }.not_to change(Container, :count)
    expect(response).to have_http_status(:unprocessable_content)
  end

  it "allows capturing an upper container before its supporting container" do
    block = create(:yard_block)
    raised = create(:yard_slot, yard_block: block, bay: 1, level: 2)
    lower = create(:yard_slot, yard_block: block, bay: 1, level: 1)

    post containers_path, params: {
      container: { number: "ABCD1234567", size: 20, container_type: "standard", category: "imp", client_id: client.id, status: "lleno" },
      initial_inventory: "1", initial_status: "lleno", initial_yard_slot_id: raised.id
    }
    expect(Container.find_by!(number: "ABCD1234567").current_yard_slot).to eq(raised)

    post containers_path, params: {
      container: { number: "ABCD7654321", size: 20, container_type: "standard", category: "imp", client_id: client.id, status: "lleno" },
      initial_inventory: "1", initial_status: "lleno", initial_yard_slot_id: lower.id
    }
    base = Container.find_by!(number: "ABCD7654321")
    expect(base.current_yard_slot).to eq(lower)
    expect(GateMovementService.supporting_other?(base)).to be(true)
  end

  it "allows an MBL container of 40 feet in an upper level without registered support" do
    block = create(:yard_block)
    anchor = create(:yard_slot, yard_block: block, bay: 1, level: 2)
    create(:yard_slot, yard_block: block, bay: 2, level: 2)
    master_bl = create(:master_bl, client: client)

    post containers_path, params: {
      container: { number: "ABCD1234567", size: 40, container_type: "standard", category: "imp", master_bl_id: master_bl.id },
      initial_inventory: "1", initial_status: "lleno", initial_yard_slot_id: anchor.id
    }
    expect(Container.find_by!(number: "ABCD1234567").current_yard_slot).to eq(anchor)
  end

  it "does not allow an initial container in a reserved upper position" do
    raised = create(:yard_slot, level: 2)
    create(:work_order, to_yard_slot: raised)

    expect {
      post containers_path, params: {
        container: { number: "ABCD1234567", size: 20, container_type: "standard", category: "imp", client_id: client.id, status: "lleno" },
        initial_inventory: "1", initial_status: "lleno", initial_yard_slot_id: raised.id
      }
    }.not_to change(Container, :count)
    expect(response).to have_http_status(:unprocessable_content)
  end

  it "completes an existing container without operational history" do
    container = create(:container, client: client, current_yard_slot: nil)
    patch container_path(container), params: {
      container: { number: container.number, size: container.size, container_type: container.container_type, category: container.category },
      initial_inventory: "1", initial_status: "lleno", initial_yard_slot_id: slot.id
    }

    expect(container.reload.current_yard_slot).to eq(slot)
    expect(InitialInventorySnapshot.find_by(record: container)).to be_present
  end

  it "does not replace an existing physical location" do
    container = create(:container, client: client, current_yard_slot: slot)
    other_slot = create(:yard_slot)
    patch container_path(container), params: {
      container: { number: container.number, size: container.size, container_type: container.container_type, category: container.category },
      initial_inventory: "1", initial_status: "lleno", initial_yard_slot_id: other_slot.id
    }

    expect(response).to have_http_status(:unprocessable_content)
    expect(container.reload.current_yard_slot).to eq(slot)
    expect(InitialInventorySnapshot.find_by(record: container)).to be_nil
  end

  it "does not allow a client to request initial capture" do
    sign_in create(:user, :cliente, client: client)
    expect {
      post containers_path, params: {
        container: { number: "ABCD1234567", size: 20, container_type: "standard", category: "imp", status: "lleno" },
        initial_inventory: "1", initial_status: "lleno", initial_yard_slot_id: slot.id
      }
    }.not_to change(Container, :count)
  end
end
