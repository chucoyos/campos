require "rails_helper"

RSpec.describe ContainerSpreadsheet do
  it "generates a template that can be read back" do
    file = Tempfile.new([ "plantilla", ".xlsx" ]).tap { |f| f.binmode; f.write(described_class.template); f.flush }
    book = Roo::Excelx.new(file.path)

    expect(book.sheets).to eq([ "Contenedores", "Mercancías", "Catálogo de embalajes", "Contenedores disponibles", "Instrucciones" ])
    expect(book.sheet("Contenedores").row(1)).to eq([ "Número", "Tamaño", "Tipo", "Categoría", "IMO" ])
    expect(book.sheet("Mercancías").row(1)).to eq([ "Número", *CargoItemSpreadsheet.new.headers(include_imo: false) ])
  end

  it "validates the container number and leaves IMO out of the cargo sheet" do
    file = Tempfile.new([ "plantilla", ".xlsx" ]).tap { |f| f.binmode; f.write(described_class.template); f.flush }
    Zip::File.open(file.path) do |zip|
      containers = Nokogiri::XML(zip.read("xl/worksheets/sheet1.xml")) { |config| config.strict }
      cargo = Nokogiri::XML(zip.read("xl/worksheets/sheet2.xml")) { |config| config.strict }
      validation = containers.at_xpath("//*[local-name()='dataValidation' and @sqref='A2:A501']")
      expect(validation["type"]).to eq("custom")
      expect(validation["showErrorMessage"]).to eq("1")
      expect(validation["error"]).to eq(I18n.t("container_import.invalid_number"))
      expect(validation.at_xpath("./*[local-name()='formula1']").text).to eq(described_class.new.send(:number_validation))
      expect(cargo.at_xpath("//*[local-name()='dataValidation' and @sqref='H2:H2001']")).to be_nil
    end
  end

  it "uses the same header style and height for containers and cargo" do
    file = Tempfile.new([ "plantilla", ".xlsx" ]).tap { |f| f.binmode; f.write(described_class.template); f.flush }
    Zip::File.open(file.path) do |zip|
      rows = %w[sheet1 sheet2].map do |sheet|
        Nokogiri::XML(zip.read("xl/worksheets/#{sheet}.xml")).at_xpath("//*[local-name()='row' and @r='1']")
      end
      expect(rows.map { |row| row["ht"] }).to eq(%w[30 30])
      styles = rows.map { |row| row.xpath("./*[local-name()='c']").map { |cell| cell["s"] }.uniq }
      expect(styles.first).to eq(styles.last)
      expect(styles.first.size).to eq(1)
      expect(styles.first.first).not_to eq("0")
    end
  end

  it "offers existing MBL containers and a dynamic list of new container numbers" do
    master_bl = create(:master_bl)
    existing = create(:container, :with_master_bl, master_bl: master_bl)
    other = create(:container, :with_master_bl)
    file = Tempfile.new([ "plantilla", ".xlsx" ]).tap do |f|
      f.binmode
      f.write(described_class.template(master_bl: master_bl))
      f.flush
    end
    book = Roo::Excelx.new(file.path)
    expect(book.sheet("Contenedores disponibles").column(1)).to include(existing.number)
    expect(book.sheet("Contenedores disponibles").column(1)).not_to include(other.number)
    Zip::File.open(file.path) do |zip|
      workbook = Nokogiri::XML(zip.read("xl/workbook.xml")) { |config| config.strict }
      cargo_sheet = Nokogiri::XML(zip.read("xl/worksheets/sheet2.xml"))
      available_sheet = Nokogiri::XML(zip.read("xl/worksheets/sheet4.xml"))
      name = workbook.at_xpath("//*[local-name()='definedName' and @name='ListaContenedoresMBL']")
      validation = cargo_sheet.at_xpath("//*[local-name()='dataValidation' and @sqref='A2:A2001']")
      expect(name.text).to include("'Contenedores disponibles'!$A$2:INDEX", "'Contenedores'!$A$2:$A$501<>\"\"", "MAX(1,1+")
      expect(validation.at_xpath("./*[local-name()='formula1']").text).to eq("ListaContenedoresMBL")
      expect(available_sheet.at_xpath("//*[local-name()='c' and @r='A3']/*[local-name()='f']").text)
        .to eq("IF('Contenedores'!A2=\"\",\"\",'Contenedores'!A2)")
      expect(available_sheet.at_xpath("//*[local-name()='c' and @r='A502']/*[local-name()='f']").text)
        .to eq("IF('Contenedores'!A501=\"\",\"\",'Contenedores'!A501)")
    end
  end
end
