require "rails_helper"

RSpec.describe CargoItemImporter do
  let(:manifest) { create(:cargo_manifest) }
  let!(:roll) { create(:cargo_packaging) }
  let!(:box) { create(:cargo_packaging, :box) }

  def import_rows(rows)
    headers = %w[Embalaje Descripción Cantidad Peso_kg Identificador_origen Generar_QR IMO]
    file = build_xlsx(rows, header: headers, filename: "mercancias.xlsx")
    described_class.new(manifest, file).call
  end

  it "imports the new six-column template and inherits IMO for general and container cargo" do
    manifest.update!(general_imo: true)
    master_bl = create(:master_bl)
    container = create(:container, :with_master_bl, master_bl: master_bl, imo: true)
    container_manifest = create(:cargo_manifest, container: container, client: master_bl.client)

    [ manifest, container_manifest ].each do |target|
      file = build_xlsx([ [ roll.code, "Rollo acero", 1, 840, nil, "No" ] ],
        header: CargoItemSpreadsheet.new.headers, filename: "mercancias.xlsx")
      result = described_class.new(target, file).call

      expect(result).to be_success
      expect(target.cargo_items.first).to be_imo
    end
  end

  it "imports mixed individual and aggregate packaging lines" do
    result = import_rows([
      [ roll.code, "Rollo acero", 1, 840, nil, "No" ],
      [ box.code, "Repuestos", 10, nil, nil, "No" ]
    ])

    expect(result).to be_success
    expect(result.created).to eq(2)
    expect(manifest.cargo_items.pluck(:quantity)).to contain_exactly(1, 10)
  end

  it "validates IMO against the manifest and rolls back mismatches" do
    manifest.update!(general_imo: true)
    result = import_rows([
      [ roll.code, "Rollo acero", 1, 840, nil, "No", "Sí" ],
      [ box.code, "Repuestos", 10, nil, nil, "No", "No" ]
    ])
    expect(result).not_to be_success
    expect(result.errors.first).to include("Fila 3", "IMO")
    expect(manifest.cargo_items.reload).to be_empty

    expect(import_rows([ [ roll.code, "Rollo acero", 1, 840, nil, "No", "Sí" ] ])).to be_success
    expect(manifest.cargo_items.first).to be_imo
  end

  it "rejects invalid IMO values instead of treating them as false" do
    result = import_rows([ [ roll.code, "Rollo", 1, 840, nil, "No", "quizás" ] ])
    expect(result).not_to be_success
    expect(result.errors.first).to include("IMO")
    expect(manifest.cargo_items.reload).to be_empty
  end

  it "treats a native false cell as an IMO value rather than a blank" do
    manifest.update!(general_imo: true)
    result = import_rows([ [ roll.code, "Rollo", 1, 840, nil, "No", false ] ])
    expect(result).not_to be_success
    expect(result.errors.first).to include("IMO")
    expect(manifest.cargo_items.reload).to be_empty
  end

  it "does not import partial data if one row is invalid" do
    result = import_rows([
      [ roll.code, "Rollo acero", 1, 840, nil, "No" ],
      [ box.code, "Repuestos", 10, 100, nil, "No" ]
    ])

    expect(result).not_to be_success
    expect(result.created).to eq(0)
    expect(manifest.cargo_items.reload).to be_empty
  end

  it "rolls back invalid imports even when the manifest is already locked" do
    result = manifest.with_lock do
      import_rows([
        [ roll.code, "Rollo acero", 1, 840, nil, "No" ],
        [ box.code, "Repuestos", 10, 100, nil, "No" ]
      ])
    end

    expect(result).not_to be_success
    expect(manifest.cargo_items.reload).to be_empty
  end

  it "rejects nonnumeric optional weights instead of silently dropping them" do
    result = import_rows([
      [ box.code, "Repuestos", 10, "peso inválido", nil, "No" ]
    ])

    expect(result).not_to be_success
    expect(result.errors.first).to include("Peso (kg)")
    expect(manifest.cargo_items.reload).to be_empty
  end
end
