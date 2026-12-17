require "rails_helper"

RSpec.describe CatalogImporter do
  def import_rows(catalog, rows)
    headers = CatalogSpreadsheet::CATALOGS.fetch(catalog).fetch(:fields)
    file = build_xlsx(rows, header: headers, filename: "catalogo.xlsx")
    described_class.new(catalog, file).call
  end

  it "omits existing clients without overwriting their data" do
    existing = create(:client, name: "Cliente", container_color: "#112233")
    result = import_rows("clients", [ [ "CLIENTE", "#abcdef" ], [ "Nuevo", nil ] ])

    expect(result.errors).to be_empty
    expect(result.skipped).to eq([ 2 ])
    expect(result.created).to eq(1)
    expect(existing.reload.container_color).to eq("#112233")
  end

  it "rolls back valid rows when a new row is invalid" do
    result = import_rows("clients", [ [ "Nuevo", nil ], [ "Otro", "rojo" ] ])

    expect(result.errors).not_to be_empty
    expect(Client.where(name: "Nuevo")).to be_empty
  end

  it "exports and imports inactive packaging with its capabilities" do
    source = create(:cargo_packaging, active: false)
    data = CatalogSpreadsheet.export("cargo_packagings", CargoPackaging.where(id: source.id))
    file = Tempfile.new([ "catalogo", ".xlsx" ])
    file.binmode
    file.write(data)
    file.flush
    source.destroy!
    upload = Rack::Test::UploadedFile.new(file.path, CatalogSpreadsheet::CONTENT_TYPE, true, original_filename: "catalogo.xlsx")

    result = described_class.new("cargo_packagings", upload).call
    expect(result.errors).to be_empty
    expect(CargoPackaging.find_by!(code: source.code)).to have_attributes(active: false, weight_required: true, qr_allowed: true)
  ensure
    file&.close!
  end

  it "round-trips clients, carriers and custom services" do
    records = {
      "clients" => create(:client, container_color: "#112233"),
      "carriers" => create(:carrier),
      "service_catalog_items" => ServiceCatalogItem.create!(
        code: "especial", name: "Servicio especial", amount: "42.50", currency: "MXN",
        active: false, sat_product_code: "81141601", sat_unit_code: "E48", tax_object: "02"
      )
    }

    records.each do |catalog, record|
      fields = CatalogSpreadsheet::CATALOGS.fetch(catalog).fetch(:fields)
      expected = record.attributes.slice(*fields)
      data = CatalogSpreadsheet.export(catalog, record.class.where(id: record.id))
      file = Tempfile.new([ "catalogo", ".xlsx" ])
      begin
        file.binmode
        file.write(data)
        file.flush
        record.destroy!
        upload = Rack::Test::UploadedFile.new(file.path, CatalogSpreadsheet::CONTENT_TYPE, true, original_filename: "catalogo.xlsx")
        result = described_class.new(catalog, upload).call

        expect(result.errors).to be_empty
        expect(record.class.find_by!(fields.first => expected.fetch(fields.first)).attributes.slice(*fields)).to eq(expected)
      ensure
        file.close!
      end
    end
  end

  it "rejects invalid service amounts rather than converting them to zero" do
    result = import_rows("service_catalog_items", [
      [ "nuevo", "Nuevo", nil, "invalid", "MXN", "true", "81141601", "E48", "02", nil ]
    ])

    expect(result.errors).not_to be_empty
    expect(ServiceCatalogItem.find_by(code: "nuevo")).to be_nil
  end

  it "omits seeded services without overwriting their configured rates" do
    service = ServiceCatalogItem.find_by!(kind: "storage")
    service.update!(amount: 100, grace_days: 7)
    result = import_rows("service_catalog_items", [
      [ "almacenaje", "Almacenaje", "storage", 500, "MXN", "true", "81141601", "E48", "02", 3 ]
    ])

    expect(result.errors).to be_empty
    expect(result.skipped).to eq([ 2 ])
    expect(service.reload).to have_attributes(amount: 100, grace_days: 7)
  end

  it "rejects a service whose code and operational type match different records" do
    storage = ServiceCatalogItem.find_by!(kind: "storage")
    other = ServiceCatalogItem.find_by!(kind: "rehandle")
    result = import_rows("service_catalog_items", [
      [ other.code, "Servicio", storage.kind, 100, "MXN", "true", "81141601", "E48", "02", 7 ]
    ])

    expect(result.errors).to be_present
    expect(result.created).to eq(0)
  end

  it "exports text beginning with an equals sign as text, not an Excel formula" do
    client = create(:client, name: "=1+1")
    bytes = CatalogSpreadsheet.export("clients", Client.where(id: client.id))
    file = Tempfile.new([ "catalogo", ".xlsx" ])
    file.binmode
    file.write(bytes)
    file.flush

    sheet = Roo::Excelx.new(file.path).sheet(0)
    expect(sheet.cell(2, 1)).to eq("=1+1")
    expect(sheet.formula(2, 1)).to be_nil
  ensure
    file&.close!
  end
end
