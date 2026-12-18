require "rails_helper"

RSpec.describe "Ingreso de carga general", type: :request do
  include ActiveSupport::Testing::TimeHelpers
  let(:client) { create(:client) }
  let(:owner) { create(:user, :cliente, client: client) }
  let(:admin) { create(:user, :admin) }
  let(:security) { create(:user, :seguridad) }
  let(:operator) { create(:user, :montacargas) }
  let(:manifest) { create(:cargo_manifest, client: client) }
  let(:packaging) { create(:cargo_packaging, :box) }
  let!(:first_item) { create(:cargo_item, cargo_manifest: manifest, cargo_packaging: packaging, quantity: 3, weight_kg: nil) }
  let!(:second_item) { create(:cargo_item, cargo_manifest: manifest, cargo_packaging: packaging, quantity: 2, weight_kg: nil) }
  let(:slot) { create(:warehouse_slot) }

  before { manifest.confirm_by!(admin) }

  def issue
    sign_in owner
    post create_general_cargo_receipt_path(manifest), params: {
      general_cargo_receipt_pass: { operator_name: "Operador", plate: "ABC123", unit_type: "caja_seca" }
    }
    expect(response).to redirect_to(general_cargo_receipt_pass_path(GeneralCargoReceiptPass.last))
    GeneralCargoReceiptPass.last
  end

  it "completes entry, discrepancy correction, confirmation and exit with the same QR" do
    sign_in owner
    get cargo_manifest_path(manifest)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Emitir pase de ingreso")
    expect { first_item.store_at!(slot, "A", operator) }.to raise_error(ActiveRecord::RecordInvalid)
    pass = issue
    receipt = pass.general_cargo_receipt
    get general_cargo_receipt_pass_path(pass)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include(pass.token)
    get general_cargo_receipt_pass_path(pass, format: :pdf)
    expect(response.media_type).to eq("application/pdf")
    expect(response.body).to start_with("%PDF")

    sign_in security
    post scan_gate_pass_path, params: { token: general_receipt_gate_pass_url(pass.token) }
    expect(response).to redirect_to(general_receipt_gate_pass_path(pass.token))
    get general_receipt_gate_pass_path(pass.token)
    expect(response).to redirect_to(general_receipt_gate_path(pass))
    get general_receipt_gate_path(pass)
    expect(response).to have_http_status(:ok)
    post complete_general_receipt_gate_path(pass)
    expect(receipt.reload).to be_in_yard
    get general_receipt_gate_pass_path(pass.token)
    expect(response).to redirect_to(gate_path)

    sign_in operator
    get forklift_path
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Operador", first_item.description)
    post report_discrepancy_general_cargo_receipt_path(receipt), params: { item_id: first_item.id, reason: "Cantidad diferente" }
    expect { first_item.store_at!(slot, "A", operator) }.to raise_error(ActiveRecord::RecordInvalid)
    second_item.store_at!(slot, "A", operator)
    expect(CargoItem.available_for_dispatch.where(id: second_item.id)).to be_empty
    get warehouse_slot_path(slot)
    expect(response.body).to include("Ubicada; recepción pendiente de confirmación.")
    dispatch_request = CargoDispatchRequest.create!(client: client, requested_by: owner, destination: "Destino")
    instruction = dispatch_request.instructions.create!(criterion: "quantity", cargo_packaging: packaging, quantity: 2)
    trip = dispatch_request.trips.create!(origin_type: "general", transport_mode: "customer", transport_name: "Propio", created_by: owner)
    selection = [ { cargo_item_id: second_item.id, instruction_id: instruction.id, quantity: 2 } ]
    expect { CargoDispatchReservationService.call(trip: trip, selections: selection) }.to raise_error(CargoDispatchReservationService::Error)

    sign_in admin
    get general_cargo_receipt_path(receipt)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include("Cantidad diferente")
    post adjust_item_general_cargo_receipt_path(receipt), params: { item_id: first_item.id, cargo_item: { quantity: 4 } }
    expect(first_item.reload.quantity).to eq(4)
    patch confirm_adjustment_general_cargo_receipt_path(receipt)
    first_item.store_at!(slot, "B", operator)
    patch confirm_general_cargo_receipt_path(receipt)
    expect(receipt.reload).to be_confirmed
    expect(CargoItem.available_for_dispatch.where(id: second_item.id)).to exist

    sign_in security
    get general_receipt_gate_pass_path(pass.token)
    expect(response).to redirect_to(general_receipt_gate_path(pass))
    post complete_general_receipt_gate_path(pass)
    expect(receipt.reload).to be_completed
    expect(pass.reload).to be_completed
    expect(receipt.events.pluck(:event)).to include("entered", "discrepancy_reported", "item_adjusted", "adjustment_confirmed", "confirmed", "exit_scanned", "exited")
  end

  context "con carga general IMO" do
    let(:manifest) { create(:cargo_manifest, client: client, general_imo: true) }

    it "la identifica en garita, montacargas y bodega" do
      pass = issue
      sign_in security
      get general_receipt_gate_path(pass)
      expect(response.body).to include("IMO")
      post complete_general_receipt_gate_path(pass)

      sign_in operator
      get forklift_path
      expect(response.body).to include("IMO", first_item.description)
      first_item.store_at!(slot, "A", operator)
      get warehouse_slot_path(slot)
      expect(response.body).to include("IMO", first_item.description)
    end
  end

  it "keeps removed pending items in the audit and does not permit an empty receipt" do
    pass = issue
    receipt = pass.general_cargo_receipt
    GeneralCargoReceiptService.enter!(pass: pass, user: security)
    GeneralCargoReceiptService.report!(receipt: receipt, item: first_item, user: operator, reason: "No llegó")
    sign_in admin
    delete remove_item_general_cargo_receipt_path(receipt, item_id: first_item.id)
    delete remove_item_general_cargo_receipt_path(receipt, item_id: second_item.id)
    expect(receipt.cargo_manifest.cargo_items).to be_empty
    patch confirm_adjustment_general_cargo_receipt_path(receipt)
    expect(receipt.reload).to be_adjustment_pending
    expect(receipt.discrepancies.open).to exist
    event = receipt.events.where(event: "item_adjusted").order(:id).first
    expect(event.details.dig("before", "id")).to eq(first_item.id)
    expect(event.details["after"]).to be_nil
  end

  it "rejects access to another client's receipt and permits cancellation before entry" do
    pass = issue
    sign_in create(:user, :cliente, client: create(:client))
    get general_cargo_receipt_pass_path(pass)
    expect(response).not_to have_http_status(:ok)
    patch cancel_general_cargo_receipt_pass_path(pass)
    expect(pass.reload).to be_active
    sign_in owner
    patch cancel_general_cargo_receipt_pass_path(pass)
    expect(pass.reload).to be_cancelled
  end

  it "reissues an expired pass but does not expire it after entry" do
    pass = issue
    travel 49.hours do
      sign_in owner
      get general_cargo_receipt_path(pass.general_cargo_receipt)
      expect(response.body).to include("Emitir pase de ingreso")
      post issue_pass_general_cargo_receipt_path(pass.general_cargo_receipt), params: {
        general_cargo_receipt_pass: { operator_name: "Otro", plate: "XYZ456", unit_type: "caja_seca" }
      }
      replacement = GeneralCargoReceiptPass.order(:id).last
      expect(pass.reload).to be_expired
      sign_in security
      post complete_general_receipt_gate_path(replacement)
      travel 49.hours
      expect(replacement.reload).to be_usable
      expect { GeneralCargoReceiptService.cancel!(pass: replacement, user: owner) }.to raise_error(GeneralCargoReceiptService::Error)
    end
  end

  it "allows the empty truck to exit after its confirmed cargo has been dispatched" do
    pass = issue
    receipt = pass.general_cargo_receipt
    GeneralCargoReceiptService.enter!(pass: pass, user: security)
    [ first_item, second_item ].each { |item| item.store_at!(slot, "A", operator) }
    GeneralCargoReceiptService.confirm!(receipt: receipt, user: admin)
    request_record = CargoDispatchRequest.create!(client: client, requested_by: owner, destination: "Destino")
    instruction = request_record.instructions.create!(criterion: "quantity", cargo_packaging: packaging, quantity: 3)
    trip = request_record.trips.create!(origin_type: "general", transport_mode: "customer", transport_name: "Propio", created_by: owner)
    CargoDispatchReservationService.call(trip: trip, selections: [ { cargo_item_id: first_item.id, instruction_id: instruction.id, quantity: 3 } ])
    trip.prepare!
    dispatch_pass = trip.passes.create!(requested_by: owner, operator_name: "Otro", plate: "DEF123", unit_type: "caja_seca")
    CargoDispatchOperationService.enter!(pass: dispatch_pass, user: security)
    CargoDispatchOperationService.report!(trip: trip, allocation: trip.allocations.first, quantity: 3, user: operator)
    CargoDispatchOperationService.confirm!(trip: trip, user: admin)
    expect(first_item.reload).to be_dispatched
    GeneralCargoReceiptService.scan_exit!(pass: pass, user: security)
    GeneralCargoReceiptService.exit!(pass: pass, user: security)
    expect(receipt.reload).to be_completed
  end

  it "protects optional photos and rejects uploads after the relevant stage" do
    pass = issue
    receipt = pass.general_cargo_receipt
    png = Base64.decode64("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/aWQAAAAASUVORK5CYII=")
    upload = Rack::Test::UploadedFile.new(StringIO.new(png), "image/png", original_filename: "foto.png")
    sign_in security
    post photos_general_cargo_receipt_path(receipt), params: { stage: "entry", photos: [ upload ] }
    expect(receipt.entry_photos.count).to eq(1)
    attachment = receipt.entry_photos_attachments.first
    get photo_general_cargo_receipt_path(receipt, photo_id: attachment.id)
    expect(response.media_type).to eq("image/png")
    sign_in owner
    get general_cargo_receipt_path(receipt)
    expect(response.body).to include(photo_general_cargo_receipt_path(receipt, photo_id: attachment.id))
    sign_in create(:user, :cliente, client: create(:client))
    get photo_general_cargo_receipt_path(receipt, photo_id: attachment.id)
    expect(response).not_to have_http_status(:ok)
    sign_in security
    post complete_general_receipt_gate_path(pass)
    post photos_general_cargo_receipt_path(receipt), params: { stage: "entry", photos: [ upload ] }
    expect(receipt.entry_photos.count).to eq(1)
    expect(receipt.events.pluck(:event)).to include("photos_added")
    [ first_item, second_item ].each { |item| item.store_at!(slot, "A", operator) }
    GeneralCargoReceiptService.confirm!(receipt: receipt, user: admin)
    get general_receipt_gate_pass_path(pass.token)
    exit_upload = Rack::Test::UploadedFile.new(StringIO.new(png), "image/png", original_filename: "salida.png")
    post photos_general_cargo_receipt_path(receipt), params: { stage: "exit", photos: [ exit_upload ] }
    expect(receipt.exit_photos.count).to eq(1)
    post complete_general_receipt_gate_path(pass)
    expect(receipt.reload).to be_completed
  end
end
