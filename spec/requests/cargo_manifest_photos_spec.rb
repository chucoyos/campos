require "rails_helper"

RSpec.describe "Fotografías de carga general", type: :request do
  let(:manifest) { create(:cargo_manifest, :legacy_general) }
  let(:admin) { create(:user, :admin) }
  let(:png) { Base64.decode64("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==") }

  def photo_blob(name = "foto.png", data: png, type: "image/png")
    ActiveStorage::Blob.create_and_upload!(io: StringIO.new(data), filename: name, content_type: type)
  end

  before { sign_in admin }

  it "muestra las tres secciones colapsables también en capturas históricas" do
    get cargo_manifest_path(manifest)
    page = Nokogiri::HTML(response.body)
    expect(page.text).to include(I18n.t("cargo_manifests.show.stage_photos_title"))
    Container::PHOTO_SECTIONS.each do |section|
      frame = page.at_css("turbo-frame#manifest_#{manifest.id}_photos_#{section}")
      expect(frame["loading"]).to eq("lazy")
      expect(frame.ancestors("details").first["open"]).to be_nil
    end
    expect(page.css('button[data-photo-upload-target="submit"]').size).to eq(3)
  end

  it "carga cada etapa y conserva su independencia al eliminar fotografías" do
    Container::PHOTO_SECTIONS.each do |section|
      post stage_photos_cargo_manifest_path(manifest, section: section), params: { photos: [ photo_blob("#{section}.png").signed_id ] }
      expect(response).to redirect_to(cargo_manifest_path(manifest))
      get stage_photos_cargo_manifest_path(manifest, section: section)
      expect(response.body).to include("#{section}.png")
    end
    photo = manifest.opening_photos_attachments.first
    get stage_photo_cargo_manifest_path(manifest, section: "opening", photo_id: photo.id)
    expect(response.body).to eq(png)

    delete stage_photo_cargo_manifest_path(manifest, section: "opening", photo_id: photo.id)
    delete stage_photos_cargo_manifest_path(manifest, section: "empty")
    expect(manifest.reload.opening_photos.count).to eq(0)
    expect(manifest.empty_photos.count).to eq(0)
    expect(manifest.deconsolidation_photos.count).to eq(1)
  end

  it "rechaza archivos inválidos, lotes excesivos y secciones ajenas" do
    invalid = photo_blob("fake.png", data: "not an image")
    post stage_photos_cargo_manifest_path(manifest, section: "opening"), params: { photos: [ invalid.signed_id ] }
    expect(flash[:alert]).to eq(I18n.t("flash.containers.photos_invalid"))
    oversized = photo_blob("grande.png", data: png + ("\0" * Container::PHOTO_MAX_SIZE))
    post stage_photos_cargo_manifest_path(manifest, section: "opening"), params: { photos: [ oversized.signed_id ] }
    expect(flash[:alert]).to eq(I18n.t("flash.containers.photos_invalid"))
    valid = photo_blob
    post stage_photos_cargo_manifest_path(manifest, section: "opening"), params: { photos: Array.new(31, valid.signed_id) }
    expect(flash[:alert]).to eq(I18n.t("containers.photos.too_many", max: 30))
    expect(manifest.reload.opening_photos.count).to eq(0)
    get stage_photos_cargo_manifest_path(manifest, section: "unknown")
    expect(response).to have_http_status(:not_found)
  end

  it "limita cada fotografía a su captura y sección" do
    other = create(:cargo_manifest)
    other.opening_photos.attach(photo_blob)
    manifest.empty_photos.attach(photo_blob("vacio.png"))
    [ other.opening_photos_attachments.first, manifest.empty_photos_attachments.first ].each do |photo|
      sign_in admin
      get stage_photo_cargo_manifest_path(manifest, section: "opening", photo_id: photo.id)
      expect(response).to have_http_status(:not_found)
      sign_in admin
      delete stage_photo_cargo_manifest_path(manifest, section: "opening", photo_id: photo.id)
      expect(response).to have_http_status(:not_found)
      expect(ActiveStorage::Attachment.exists?(photo.id)).to be(true)
    end
  end

  it "permite consultar al cliente titular y Seguridad, pero no gestionar fotos" do
    manifest.opening_photos.attach(photo_blob)
    photo = manifest.opening_photos_attachments.first
    [ create(:user, :cliente, client: manifest.client), create(:user, :seguridad) ].each do |user|
      sign_in user
      get stage_photo_cargo_manifest_path(manifest, section: "opening", photo_id: photo.id)
      expect(response).to have_http_status(:ok)
      get cargo_manifest_path(manifest)
      expect(response.body).not_to include('data-photo-upload-target="submit"')
      post stage_photos_cargo_manifest_path(manifest, section: "opening"), params: { photos: [ photo_blob("otra.png").signed_id ] }
      expect(manifest.reload.opening_photos.count).to eq(1)
      sign_in user
      delete stage_photo_cargo_manifest_path(manifest, section: "opening", photo_id: photo.id)
      expect(manifest.reload.opening_photos.count).to eq(1)
    end
  end

  it "no permite el acceso a otros clientes ni a Montacargas" do
    manifest.opening_photos.attach(photo_blob)
    photo = manifest.opening_photos_attachments.first
    [ create(:user, :cliente, client: create(:client)), create(:user, :montacargas) ].each do |user|
      sign_in user
      get stage_photo_cargo_manifest_path(manifest, section: "opening", photo_id: photo.id)
      expect(response).not_to have_http_status(:ok)
    end
  end

  it "no ofrece ni acepta fotos de etapa en capturas de contenedor" do
    owner = create(:client)
    container = create(:container, :with_master_bl, master_bl: create(:master_bl, client: owner))
    with_container = create(:cargo_manifest, client: owner, container: container)
    expect(with_container.reload.container_id).to be_present
    get cargo_manifest_path(with_container)
    expect(response.body).not_to include("manifest_#{with_container.id}_photos_opening")
    post stage_photos_cargo_manifest_path(with_container, section: "opening"), params: { photos: [ photo_blob.signed_id ] }
    expect(with_container.reload.opening_photos).not_to be_attached
  end

  it "impide convertir una captura con fotografías en una captura de contenedor" do
    manifest.opening_photos.attach(photo_blob)
    container = create(:container, :with_master_bl, master_bl: create(:master_bl, client: manifest.client))
    patch cargo_manifest_path(manifest), params: { cargo_manifest: { client_id: manifest.client_id, container_id: container.id } }
    expect(response).to have_http_status(:unprocessable_content)
    expect(manifest.reload.container_id).to be_nil
    expect(manifest.opening_photos).to be_attached

    manifest.container = build(:container, :with_master_bl, master_bl: build(:master_bl, client: manifest.client))
    expect(manifest).not_to be_valid
  end

  it "permite gestionar fotos tras completar la recepción sin alterar las fotos de Garita" do
    current = create(:cargo_manifest)
    item = create(:cargo_item, cargo_manifest: current)
    current.confirm_by!(admin)
    pass = GeneralCargoReceiptService.issue!(manifest: current, user: admin,
      attributes: { operator_name: "Operador", plate: "ABC123", unit_type: "caja_seca" })
    receipt = pass.general_cargo_receipt
    receipt.entry_photos.attach(photo_blob("entrada.png"))
    receipt.exit_photos.attach(photo_blob("salida.png"))
    GeneralCargoReceiptService.enter!(pass: pass, user: admin)
    item.store_at!(create(:warehouse_slot), "A", create(:user, :montacargas))
    GeneralCargoReceiptService.confirm!(receipt: receipt, user: admin)
    GeneralCargoReceiptService.scan_exit!(pass: pass, user: admin)
    GeneralCargoReceiptService.exit!(pass: pass, user: admin)
    expect(receipt.reload).to be_completed

    post stage_photos_cargo_manifest_path(current, section: "opening"), params: { photos: [ photo_blob.signed_id ] }
    expect(current.reload.opening_photos.count).to eq(1)
    delete stage_photos_cargo_manifest_path(current, section: "opening")
    expect(current.reload.opening_photos).not_to be_attached
    expect(receipt.reload.entry_photos.map(&:filename).map(&:to_s)).to eq([ "entrada.png" ])
    expect(receipt.exit_photos.map(&:filename).map(&:to_s)).to eq([ "salida.png" ])
  end

  it "encola y recupera un ZIP vigente por etapa, e invalida el resultado al cambiar las fotos" do
    manifest.opening_photos.attach(photo_blob)
    expect { post zip_stage_photos_cargo_manifest_path(manifest, section: "opening"), as: :turbo_stream }
      .to have_enqueued_job(CargoManifestPhotosZipJob).with(manifest.id, "opening", admin.id, hash_including(host: "www.example.com"))
    CargoManifestPhotosZipJob.perform_now(manifest.id, "opening", admin.id)
    zip = manifest.ready_stage_photos_zip("opening")
    expect(zip).to be_present
    entries = []
    Zip::File.open_buffer(StringIO.new(zip.download)) { |archive| entries = archive.map(&:name) }
    expect(entries).to eq([ "001_foto.png" ])
    expect(manifest.ready_stage_photos_zip("empty")).to be_nil
    expect(create(:cargo_manifest).ready_stage_photos_zip("opening")).to be_nil
    manifest.opening_photos.attach(photo_blob("nueva.png"))
    expect(manifest.ready_stage_photos_zip("opening")).to be_nil
  end

  it "impide solicitar el ZIP a otro cliente" do
    manifest.opening_photos.attach(photo_blob)
    sign_in create(:user, :cliente, client: create(:client))
    expect { post zip_stage_photos_cargo_manifest_path(manifest, section: "opening"), as: :turbo_stream }
      .not_to have_enqueued_job(CargoManifestPhotosZipJob)
    expect(response).not_to have_http_status(:ok)
  end

  it "no publica el ZIP cuando cambian las fotos durante su generación" do
    manifest.opening_photos.attach(photo_blob)
    job = CargoManifestPhotosZipJob.new
    allow(job).to receive(:build_zip).and_wrap_original do |original, photos|
      zip = original.call(photos)
      manifest.opening_photos.attach(photo_blob("nueva.png"))
      zip
    end
    allow(job).to receive(:broadcast).and_call_original
    expect(job).to receive(:broadcast).with(:failed).and_call_original
    expect { job.perform(manifest.id, "opening", admin.id) }
      .to have_broadcasted_to("cargo_manifest_photos_zip:#{manifest.id}:#{admin.id}:opening").at_least(:once)
    expect(manifest.ready_stage_photos_zip("opening")).to be_nil
  end
end
