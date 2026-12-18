require "roo"

# Crea los contenedores de un MBL a partir de un Excel. Es todo o nada:
# si alguna fila es inválida no se guarda ninguna.
class ContainerImporter
  MAX_ROWS = 500
  MAX_FILE_SIZE = 2.megabytes
  TYPE_ALIASES = { "standard" => "standard", "estandar" => "standard", "dc" => "standard", "hc" => "hq", "hq" => "hq" }.freeze
  CATEGORY_ALIASES = { "imp" => "imp", "exp" => "exp", "n/a" => "not_applicable", "not_applicable" => "not_applicable",
                       "empty" => "empty" }.freeze

  Result = Struct.new(:created, :cargo_created, :errors, keyword_init: true) do
    def success? = errors.empty?
  end

  def initialize(master_bl, file, user: nil)
    @master_bl = master_bl
    @file = file
    @user = user
  end

  def call
    return failure(I18n.t("container_import.errors.no_file")) if @file.blank?
    return failure(I18n.t("container_import.errors.invalid_file")) unless valid_file?

    workbook = Roo::Excelx.new(@file.path, extension: :xlsx)
    allowed_sheets = [ I18n.t("container_import.sheet"), I18n.t("cargo_import.sheet"),
                       I18n.t("cargo_import.catalog_sheet"), I18n.t("container_import.instructions_sheet"),
                       I18n.t("container_import.available_sheet") ]
    return failure(I18n.t("container_import.errors.invalid_sheets")) if allowed_sheets.drop(1).include?(workbook.sheets.first)
    return failure(I18n.t("container_import.errors.invalid_sheets")) if workbook.sheets.drop(1).any? { |name| !allowed_sheets.include?(name) }

    rows = read_rows(workbook.sheet(0), 5)
    cargo_sheet = workbook.sheets.include?(I18n.t("cargo_import.sheet")) ? workbook.sheet(I18n.t("cargo_import.sheet")) : nil
    if cargo_sheet
      headers = [ Container.human_attribute_name(:number) ] + CargoItemSpreadsheet.new.headers(include_imo: false)
      actual_headers = cargo_sheet.row(1).first(8)
      return failure(I18n.t("container_import.errors.invalid_headers")) unless [ headers, headers + [ Container.human_attribute_name(:imo) ] ].include?(actual_headers)
    end
    cargo_rows = cargo_sheet ? read_rows(cargo_sheet, 8) : []
    if cargo_sheet && actual_headers == headers && cargo_rows.any? { |row| !SpreadsheetBoolean.blank?(row[8]) }
      return failure(I18n.t("container_import.errors.invalid_headers"))
    end
    return failure(I18n.t("container_import.errors.empty")) if rows.empty? && cargo_rows.empty?
    return failure(I18n.t("container_import.errors.too_many", max: MAX_ROWS)) if rows.size > MAX_ROWS
    return failure(I18n.t("cargo_import.errors.too_many", max: CargoItemImporter::MAX_ROWS)) if cargo_rows.size > CargoItemImporter::MAX_ROWS

    save(rows, cargo_rows)
  rescue ActiveRecord::RecordNotUnique
    failure(I18n.t("container_import.errors.concurrent_conflict"))
  rescue Zip::Error, ArgumentError, IOError, Roo::HeaderRowNotFoundError, Nokogiri::XML::SyntaxError
    failure(I18n.t("container_import.errors.invalid_file"))
  end

  private

  def valid_file?
    File.extname(@file.original_filename.to_s).casecmp?(".xlsx") && @file.size <= MAX_FILE_SIZE
  end

  def read_rows(sheet, columns)
    return [] unless sheet.last_row

    (2..sheet.last_row).filter_map do |index|
      values = sheet.row(index).first(columns)
      [ index, *values ] if values.any? { |value| !SpreadsheetBoolean.blank?(value) }
    end
  end

  def save(rows, cargo_rows)
    errors = []
    cargo_created = 0

    Container.transaction do
      rows.each do |index, number, size, type, category, imo_value|
        imo = SpreadsheetBoolean.parse(imo_value)
        container = @master_bl.containers.build(number: number.to_s, size: parse_size(size), container_type: parse_type(type),
                                                category: parse_category(category), imo: imo.nil? ? false : imo)
        container.valid?
        container.errors.add(:imo, :inclusion) if !SpreadsheetBoolean.blank?(imo_value) && imo.nil?
        next if container.errors.empty? && container.save

        errors << I18n.t("container_import.errors.row", row: index, messages: container.errors.full_messages.to_sentence)
      end
      if errors.empty?
        cargo_created = import_cargo(cargo_rows, errors)
      end
      raise ActiveRecord::Rollback if errors.any?
    end

    Result.new(created: errors.empty? ? rows.size : 0, cargo_created: errors.empty? ? cargo_created : 0, errors: errors)
  end

  def import_cargo(rows, errors)
    groups = rows.group_by { |row| row[1].to_s.gsub(/[\s-]/, "").upcase }
    count = 0
    groups.sort.each do |number, items|
      containers = @master_bl.containers.where(number: number).limit(2).to_a
      if containers.size != 1
        items.each { |row| errors << I18n.t("container_import.errors.cargo_reference", row: row[0], number: number) }
        next
      end

      container = containers.first
      container.lock!
      manifest = CargoManifest.lock.find_by(container_id: container.id)
      unless manifest
        manifest = CargoManifest.new(container: container, client: @master_bl.client)
        unless Pundit.policy!(@user, manifest).create?
          errors << I18n.t("container_import.errors.cargo_forbidden", number: number)
          next
        end
        unless manifest.save
          errors << I18n.t("container_import.errors.cargo_manifest", number: number, messages: manifest.errors.full_messages.to_sentence)
          next
        end
      end
      unless Pundit.policy!(@user, manifest).import?
        errors << I18n.t("container_import.errors.cargo_forbidden", number: number)
        next
      end
      result = CargoItemImporter.new(manifest, nil).import_rows(items.map { |row| [ row[0], *row.drop(2) ] })
      count += result.created
      errors.concat(result.errors.map { |error| "#{I18n.t('cargo_import.sheet')}: #{error}" })
    end
    count
  end

  def parse_size(value)
    Integer(value.to_s.strip.delete_suffix(".0"), exception: false)
  end

  def parse_type(value)
    key = I18n.transliterate(value.to_s).strip.downcase
    TYPE_ALIASES.fetch(key, key.presence)
  end

  def parse_category(value)
    key = I18n.transliterate(value.to_s).strip.downcase
    CATEGORY_ALIASES.fetch(key, key.presence)
  end

  def failure(message)
    Result.new(created: 0, cargo_created: 0, errors: [ message ])
  end
end
