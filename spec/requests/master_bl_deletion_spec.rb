require "rails_helper"

RSpec.describe "Eliminación de MBL", type: :request do
  let(:admin) { create(:user, :admin) }
  let(:master_bl) { create(:master_bl) }
  let(:container) { create(:container, :with_master_bl, master_bl: master_bl) }
  let(:manifest) { create(:cargo_manifest, container: container, client: master_bl.client) }
  let(:item) { create(:cargo_item, cargo_manifest: manifest) }

  before { sign_in admin }

  def review_token
    get confirm_destroy_master_bl_path(master_bl)
    Nokogiri::HTML(response.body).at_css('input[name="confirmation_token"]')&.[]("value")
  end

  def forced_token
    MasterBlDeletion.new(master_bl: master_bl, user: admin).preview.token
  end

  it "opens the review from the MBL detail and list instead of deleting immediately" do
    get master_bl_path(master_bl)
    expect(Nokogiri::HTML(response.body).at_css("a[href='#{confirm_destroy_master_bl_path(master_bl)}']")).to be_present
    get master_bls_path
    expect(Nokogiri::HTML(response.body).at_css("a[href='#{confirm_destroy_master_bl_path(master_bl)}']")).to be_present
  end

  it "reviews and removes active containers, confirmed initial inventory, events and attachments" do
    InitialInventorySnapshot.create!(record: master_bl, created_by: admin)
    InitialInventorySnapshot.create!(record: container, created_by: admin)
    capture = InitialCargoCapture.new(manifest: manifest, user: admin)
    capture.start!
    expect(capture.stage_item!(item: item, slot_id: create(:warehouse_slot).id, section: "A", source_date: "")).to be_truthy
    capture.complete!
    master_bl.document.attach(io: StringIO.new("%PDF-1.4"), filename: "mbl.pdf", content_type: "application/pdf")
    container.opening_photos.attach(io: StringIO.new("imagen"), filename: "foto.jpg", content_type: "image/jpeg")
    event_id = manifest.events.sole.id
    snapshot_ids = InitialInventorySnapshot.where(record: [ master_bl, container, manifest, item ]).pluck(:id)
    attachment_ids = ActiveStorage::Attachment.where(record: [ master_bl, container ]).pluck(:id)
    expect(snapshot_ids.size).to eq(4)
    expect(attachment_ids.size).to eq(2)

    token = review_token
    expect(response.body).to include(container.number, "confirmada", "Inventario inicial", "partidas: 1", "registros de inventario inicial: 4", "archivos adjuntos: 2")
    expect(response.body).to include("La mercancía eliminada dejará de aparecer como inventario")

    delete master_bl_path(master_bl), params: { confirmation_token: token }

    expect(response).to redirect_to(master_bls_path)
    expect(MasterBl.exists?(master_bl.id)).to be false
    expect(Container.exists?(container.id)).to be false
    expect(CargoManifest.exists?(manifest.id)).to be false
    expect(CargoItem.exists?(item.id)).to be false
    expect(CargoManifestEvent.exists?(event_id)).to be false
    expect(InitialInventorySnapshot.where(id: snapshot_ids)).to be_empty
    expect(ActiveStorage::Attachment.where(id: attachment_ids)).to be_empty
  end

  it "rejects the entire operation when any container is not active" do
    container
    other = create(:container, :with_master_bl, master_bl: master_bl)
    other.llenar!
    token = forced_token
    expect(review_token).to be_nil
    expect(response.body).to include(other.number, "no están en activo")

    delete master_bl_path(master_bl), params: { confirmation_token: token }

    expect(flash[:alert]).to include(other.number)
    expect(MasterBl.exists?(master_bl.id)).to be true
    expect(Container.where(id: [ container.id, other.id ]).count).to eq(2)
  end

  it "deletes multiple captures and containers together" do
    item
    other_container = create(:container, :with_master_bl, master_bl: master_bl)
    other_manifest = create(:cargo_manifest, container: other_container, client: master_bl.client)
    other_item = create(:cargo_item, cargo_manifest: other_manifest)
    token = review_token

    delete master_bl_path(master_bl), params: { confirmation_token: token }

    expect(response).to redirect_to(master_bls_path)
    expect(Container.where(id: [ container.id, other_container.id ])).to be_empty
    expect(CargoItem.where(id: [ item.id, other_item.id ])).to be_empty
  end

  it "blocks active containers that are closed or located in the yard" do
    container.update!(current_yard_slot: create(:yard_slot))
    closed = create(:container, :with_master_bl, master_bl: master_bl)
    closed.close_cycle!
    expect(review_token).to be_nil
    expect(response.body).to include(container.number, closed.number)
  end

  it "blocks operational references even if the request bypasses the confirmation page" do
    create(:container_assignment, container: container)
    request_record = CargoDispatchRequest.create!(client: master_bl.client, requested_by: admin, destination: "Destino")
    request_record.instructions.create!(criterion: "all", container: container)
    token = forced_token
    expect(review_token).to be_nil
    expect(response.body).to include("asignaciones", "instrucciones de despacho", container.number)

    delete master_bl_path(master_bl), params: { confirmation_token: token }

    expect(flash[:alert]).to include("asignaciones", "instrucciones de despacho")
    expect(Container.exists?(container.id)).to be true
  end

  it "blocks cargo movement history, work schedules and yard sections" do
    item
    manifest.confirm_by!(admin)
    item.store_at!(create(:warehouse_slot), "A", admin)
    create(:work_schedule, master_bl: master_bl)
    area = create(:yard_area, client: master_bl.client)
    create(:yard_area_section, yard_area: area, master_bl: master_bl)
    token = forced_token
    expect(review_token).to be_nil
    expect(response.body).to include("movimientos", "listas de trabajo", "secciones de patio")

    delete master_bl_path(master_bl), params: { confirmation_token: token }

    expect(flash[:alert]).to include("movimientos", "listas de trabajo", "secciones de patio")
    expect(item.reload.movements.count).to eq(1)
  end

  it "rejects a stale review if cargo changes" do
    item
    token = review_token
    item.update!(description: "Modificada")

    delete master_bl_path(master_bl), params: { confirmation_token: token }

    expect(flash[:alert]).to eq(I18n.t("master_bls.deletion.stale"))
    expect(item.reload.description).to eq("Modificada")
  end

  it "rejects a stale review when a document is attached" do
    container
    token = review_token
    master_bl.document.attach(io: StringIO.new("%PDF-1.4"), filename: "mbl.pdf", content_type: "application/pdf")

    delete master_bl_path(master_bl), params: { confirmation_token: token }

    expect(flash[:alert]).to eq(I18n.t("master_bls.deletion.stale"))
    expect(master_bl.reload.document).to be_attached
  end

  it "rejects a stale review if a container or an operational reference is added" do
    container
    token = review_token
    create(:container, :with_master_bl, master_bl: master_bl)
    delete master_bl_path(master_bl), params: { confirmation_token: token }
    expect(flash[:alert]).to eq(I18n.t("master_bls.deletion.stale"))

    token = review_token
    create(:container_assignment, container: container)
    delete master_bl_path(master_bl), params: { confirmation_token: token }
    expect(flash[:alert]).to eq(I18n.t("master_bls.deletion.stale"))
    expect(MasterBl.exists?(master_bl.id)).to be true
  end

  it "rejects altered tokens and tokens belonging to another administrator" do
    item
    token = review_token
    delete master_bl_path(master_bl), params: { confirmation_token: "inválido" }
    expect(flash[:alert]).to eq(I18n.t("master_bls.deletion.stale"))

    sign_out admin
    sign_in create(:user, :admin)
    delete master_bl_path(master_bl), params: { confirmation_token: token }
    expect(flash[:alert]).to eq(I18n.t("master_bls.deletion.stale"))
    expect(CargoItem.exists?(item.id)).to be true
  end

  it "rolls back captures, events and earlier containers if a later deletion fails" do
    item
    manifest.confirm_by!(admin)
    other = create(:container, :with_master_bl, master_bl: master_bl)
    token = review_token
    allow_any_instance_of(Container).to receive(:destroy!).and_wrap_original do |original|
      raise ActiveRecord::RecordNotDestroyed.new("fallo", original.receiver) if original.receiver.id == other.id
      original.call
    end

    delete master_bl_path(master_bl), params: { confirmation_token: token }

    expect(flash[:alert]).to include("No se eliminó el MBL")
    expect(MasterBl.exists?(master_bl.id)).to be true
    expect(Container.where(id: [ container.id, other.id ]).count).to eq(2)
    expect(manifest.reload.events.count).to eq(1)
    expect(CargoItem.exists?(item.id)).to be true
  end

  it "rolls back and reports a database restriction detected during deletion" do
    item
    token = review_token
    allow_any_instance_of(MasterBl).to receive(:destroy!).and_raise(ActiveRecord::InvalidForeignKey, "referencia concurrente")

    delete master_bl_path(master_bl), params: { confirmation_token: token }

    expect(flash[:alert]).to eq(I18n.t("master_bls.deletion.references_changed"))
    expect(MasterBl.exists?(master_bl.id)).to be true
    expect(Container.exists?(container.id)).to be true
    expect(CargoItem.exists?(item.id)).to be true
  end

  it "does not allow the owner or Seguridad to review or delete" do
    item
    token = review_token
    sign_out admin
    owner = create(:user, :cliente, client: master_bl.client)
    sign_in owner
    get confirm_destroy_master_bl_path(master_bl)
    expect(response).not_to have_http_status(:success)
    delete master_bl_path(master_bl), params: { confirmation_token: token }
    expect(MasterBl.exists?(master_bl.id)).to be true
    sign_out owner
    sign_in create(:user, :seguridad)
    get confirm_destroy_master_bl_path(master_bl)
    expect(response).not_to have_http_status(:success)
    delete master_bl_path(master_bl), params: { confirmation_token: token }
    expect(MasterBl.exists?(master_bl.id)).to be true
  end
end
