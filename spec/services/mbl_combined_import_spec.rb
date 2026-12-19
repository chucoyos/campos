require "rails_helper"

RSpec.describe ContainerImporter do
  let(:master_bl) { create(:master_bl) }
  let(:user) { create(:user, :admin) }
  let!(:packaging) { create(:cargo_packaging) }

  def workbook(containers, cargo, headers: [ Container.human_attribute_name(:number), *CargoItemSpreadsheet.new.headers(include_imo: false) ], available_sheet: false)
    package = Axlsx::Package.new
    package.workbook.add_worksheet(name: "Contenedores") do |sheet|
      sheet.add_row %w[Número Tamaño Tipo Categoría IMO]
      containers.each { |row| sheet.add_row row }
    end
    package.workbook.add_worksheet(name: "Mercancías") do |sheet|
      sheet.add_row headers
      cargo.each { |row| sheet.add_row row }
    end
    package.workbook.add_worksheet(name: I18n.t("container_import.available_sheet")) if available_sheet
    file = Tempfile.new([ "mbl", ".xlsx" ])
    file.binmode
    file.write(package.to_stream.read)
    file.flush
    Rack::Test::UploadedFile.new(file.path, ContainerSpreadsheet::CONTENT_TYPE, true, original_filename: "mbl.xlsx")
  end

  def import(containers, cargo, **options)
    described_class.new(master_bl, workbook(containers, cargo, **options), user: user).call
  end

  it "creates containers and draft captures inheriting IMO and with QR" do
    result = import([ [ "MSKU1234567", 20, "DC", "Imp", "Sí" ] ],
      [ [ "msku-1234567", packaging.code, "Rollo", 1, 800, "R1", "Sí" ] ])

    expect(result).to be_success
    expect([ result.created, result.cargo_created ]).to eq([ 1, 1 ])
    manifest = master_bl.containers.first.cargo_manifest
    expect(manifest).to be_draft
    expect(manifest.client).to eq(master_bl.client)
    expect(manifest.cargo_items.first).to have_attributes(imo?: true, origin_identifier: "R1")
    expect(manifest.cargo_items.first.qr_token).to be_present
  end

  it "accepts the previous cargo header and validates its optional IMO value" do
    headers = [ Container.human_attribute_name(:number), *CargoItemSpreadsheet.new.headers(include_imo: true) ]
    result = import([ [ "MSKU1234567", 20, "DC", "Imp", "Sí" ] ],
      [ [ "MSKU1234567", packaging.code, "Rollo", 1, 800, nil, "No", "Sí" ] ], headers: headers)

    expect(result).to be_success
    expect(master_bl.containers.first.cargo_manifest.cargo_items.first).to be_imo
  end

  it "rejects an IMO value without an IMO header" do
    result = import([ [ "MSKU1234567", 20, "DC", "Imp" ] ],
      [ [ "MSKU1234567", packaging.code, "Rollo", 1, 800, nil, "No", "Sí" ] ])

    expect(result).not_to be_success
    expect(result.errors).to include(I18n.t("container_import.errors.invalid_headers"))
    expect(master_bl.containers.count).to eq(0)
  end

  it "rejects origin identifier duplicates across containers in this MBL regardless of case" do
    result = import(
      [ [ "MSKU1234567", 20, "DC", "Imp" ], [ "TGHU7654321", 40, "HC", "Exp" ] ],
      [ [ "MSKU1234567", packaging.code, "Rollo", 1, 800, "Pallet-A7", "No" ],
        [ "TGHU7654321", packaging.code, "Rollo", 1, 800, "pALLET-a7", "No" ] ]
    )

    expect(result).not_to be_success
    expect(result.errors.join).to include("Identificador de origen")
    expect(master_bl.containers.count).to eq(0)
    expect(CargoManifest.count).to eq(0)
    expect(CargoItem.count).to eq(0)
  end

  it "accepts the auxiliary container list without importing it as data" do
    result = import([ [ "MSKU1234567", 20, "DC", "Imp" ] ],
      [ [ "MSKU1234567", packaging.code, "Rollo", 1, 800 ] ], available_sheet: true)

    expect(result).to be_success
    expect([ result.created, result.cargo_created ]).to eq([ 1, 1 ])
  end

  it "appends cargo to an existing draft without requiring a container row" do
    container = create(:container, :with_master_bl, master_bl: master_bl)
    manifest = create(:cargo_manifest, container: container, client: master_bl.client)
    create(:cargo_item, cargo_manifest: manifest, cargo_packaging: packaging)
    result = import([], [ [ container.number, packaging.code, "Rollo", 1, 800 ] ])

    expect(result).to be_success
    expect([ result.created, result.cargo_created, manifest.cargo_items.count ]).to eq([ 0, 1, 2 ])
  end

  it "creates a draft capture for an existing container when needed" do
    container = create(:container, :with_master_bl, master_bl: master_bl)
    result = import([], [ [ container.number, packaging.code, "Rollo", 1, 800 ] ])

    expect(result).to be_success
    expect(container.reload.cargo_manifest).to be_draft
    expect(container.cargo_manifest.cargo_items.count).to eq(1)
  end

  it "rejects an existing container in the container sheet" do
    container = create(:container, :with_master_bl, master_bl: master_bl)
    result = import([ [ container.number, 20, "DC", "Imp" ] ], [ [ container.number, packaging.code, "Rollo", 1, 800 ] ])

    expect(result).not_to be_success
    expect(container.reload.cargo_manifest).to be_nil
  end

  it "rolls back all records if cargo is invalid or references another MBL" do
    foreign = create(:container, :with_master_bl)
    result = import([ [ "MSKU1234567", 20, "DC", "Imp", "Sí" ] ],
      [ [ "MSKU1234567", packaging.code, "Rollo", 1, 800, nil, "No", "No" ],
        [ foreign.number, packaging.code, "Rollo", 1, 800 ] ],
      headers: [ Container.human_attribute_name(:number), *CargoItemSpreadsheet.new.headers(include_imo: true) ])

    expect(result).not_to be_success
    expect(result.errors.join).to include("IMO", "fila 3")
    expect(master_bl.containers.count).to eq(0)
    expect(CargoManifest.count).to eq(0)
  end

  it "rejects confirmed captures and leaves other newly created containers untouched" do
    container = create(:container, :with_master_bl, master_bl: master_bl)
    create(:cargo_manifest, :confirmed, container: container, client: master_bl.client)
    expect(CargoManifest).to receive(:lock).and_call_original
    result = import([ [ "MSKU1234567", 20, "DC", "Imp" ] ], [ [ container.number, packaging.code, "Rollo", 1, 800 ] ])

    expect(result).not_to be_success
    expect(master_bl.containers.count).to eq(1)
    expect(CargoItem.count).to eq(0)
  end

  it "rechecks the capture after it is confirmed before the lock is acquired" do
    container = create(:container, :with_master_bl, master_bl: master_bl)
    manifest = create(:cargo_manifest, container: container, client: master_bl.client)
    create(:cargo_item, cargo_manifest: manifest, cargo_packaging: packaging)
    allow(CargoManifest).to receive(:lock).and_wrap_original do |original, *args|
      manifest.confirm_by!(user)
      original.call(*args)
    end

    result = import([], [ [ container.number, packaging.code, "Rollo", 1, 800 ] ])

    expect(result).not_to be_success
    expect(manifest.cargo_items.count).to eq(1)
  end

  it "refuses cargo when the user cannot import the capture" do
    container = create(:container, :with_master_bl, master_bl: master_bl)
    other_user = create(:user, :cliente)
    file = workbook([], [ [ container.number, packaging.code, "Rollo", 1, 800 ] ])
    result = described_class.new(master_bl, file, user: other_user).call

    expect(result).not_to be_success
    expect(container.reload.cargo_manifest).to be_nil
  end

  it "does not import into an initial inventory capture" do
    container = create(:container, :with_master_bl, master_bl: master_bl)
    manifest = create(:cargo_manifest, container: container, client: master_bl.client, initial_inventory: true)
    result = import([], [ [ container.number, packaging.code, "Rollo", 1, 800 ] ])

    expect(result).not_to be_success
    expect(manifest.cargo_items.count).to eq(0)
  end

  it "rejects malformed cargo headers instead of ignoring rows" do
    result = import([ [ "MSKU1234567", 20, "DC", "Imp" ] ], [], headers: [ "Incorrecto" ])
    expect(result).not_to be_success
    expect(master_bl.containers.count).to eq(0)
  end
end
