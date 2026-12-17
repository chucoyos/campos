class CatalogSpreadsheet
  CONTENT_TYPE = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet".freeze
  CATALOGS = {
    "clients" => { model: Client, fields: %w[name container_color] },
    "carriers" => { model: Carrier, fields: %w[name] },
    "service_catalog_items" => {
      model: ServiceCatalogItem,
      fields: %w[code name kind amount currency active sat_product_code sat_unit_code tax_object grace_days]
    },
    "cargo_packagings" => {
      model: CargoPackaging,
      fields: %w[code name tracking_mode weight_required qr_allowed active]
    }
  }.freeze

  def self.export(catalog, records)
    config = CATALOGS.fetch(catalog)
    fields = config.fetch(:fields)
    package = Axlsx::Package.new
    package.workbook.add_worksheet(name: "Catálogo") do |sheet|
      sheet.add_row fields, types: Array.new(fields.size, :string)
      records.each do |record|
        values = fields.map do |field|
          value = record.public_send(field)
          value.is_a?(BigDecimal) ? value.to_s("F") : value&.to_s
        end
        sheet.add_row values, types: Array.new(fields.size, :string)
      end
      sheet.column_widths(*Array.new(fields.size, 24))
    end
    package.to_stream.read
  end
end
