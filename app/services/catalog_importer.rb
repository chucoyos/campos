require "roo"

class CatalogImporter
  MAX_FILE_SIZE = 5.megabytes
  MAX_ROWS = 2_000
  BOOLEAN_FIELDS = %w[active weight_required qr_allowed].freeze
  Result = Struct.new(:created, :skipped, :errors, keyword_init: true)

  def initialize(catalog, file)
    @config = CatalogSpreadsheet::CATALOGS.fetch(catalog)
    @file = file
  end

  def call
    return failure(I18n.t("catalog_transfer.invalid_file")) unless valid_file?

    sheet = Roo::Excelx.new(@file.path, extension: :xlsx).sheet(0)
    fields = @config.fetch(:fields)
    return failure(I18n.t("catalog_transfer.invalid_headers")) unless sheet.row(1) == fields
    return failure(I18n.t("catalog_transfer.too_many", max: MAX_ROWS)) if sheet.last_row.to_i - 1 > MAX_ROWS

    rows = (2..sheet.last_row.to_i).filter_map do |index|
      cells = sheet.row(index).first(fields.size)
      [ index, fields.zip(cells).to_h ] if cells.any?(&:present?)
    end
    return failure(I18n.t("catalog_transfer.empty")) if rows.empty?

    import(rows)
  rescue Zip::Error, ArgumentError, IOError, Roo::HeaderRowNotFoundError, Nokogiri::XML::SyntaxError
    failure(I18n.t("catalog_transfer.invalid_file"))
  end

  private

  def valid_file?
    @file.present? && File.extname(@file.original_filename.to_s).casecmp?(".xlsx") && @file.size <= MAX_FILE_SIZE
  end

  def import(rows)
    created = 0
    skipped = []
    errors = []
    model = @config.fetch(:model)

    model.transaction do
      rows.each do |number, values|
        invalid_boolean = BOOLEAN_FIELDS.intersection(values.keys).find do |field|
          !%w[true false].include?(values[field].to_s.strip.downcase)
        end
        if invalid_boolean
          errors << I18n.t("catalog_transfer.invalid_boolean", row: number, field: invalid_boolean)
          next
        end

        if model == ServiceCatalogItem &&
            (BigDecimal(values["amount"].to_s, exception: false)&.finite? != true ||
              (values["grace_days"].present? && Integer(values["grace_days"].to_s, exception: false).nil?))
          errors << I18n.t("catalog_transfer.invalid_number", row: number)
          next
        end

        matches = existing_records(model, values)
        if matches.size > 1
          errors << I18n.t("catalog_transfer.ambiguous", row: number)
        elsif matches.one?
          skipped << number
        else
          record = model.new(values)
          if record.save
            created += 1
          else
            errors << I18n.t("catalog_transfer.row_error", row: number, message: record.errors.full_messages.to_sentence)
          end
        end
      end
      raise ActiveRecord::Rollback if errors.any?
    end
    Result.new(created: errors.empty? ? created : 0, skipped:, errors:)
  rescue ActiveRecord::RecordNotUnique
    failure(I18n.t("catalog_transfer.concurrent_conflict"))
  end

  def existing_records(model, values)
    if model == Client || model == Carrier
      name = values["name"].to_s.strip
      return [] if name.blank?

      model.where("LOWER(name) = ?", name.downcase).limit(2).to_a
    elsif model == ServiceCatalogItem
      code = values["code"].to_s.strip.downcase
      kind = values["kind"].to_s.strip.presence
      model.where(code: code).or(model.where(kind: kind).where.not(kind: nil)).limit(2).to_a
    else
      model.where(code: values["code"].to_s.strip.downcase).limit(2).to_a
    end
  end

  def failure(message)
    Result.new(created: 0, skipped: [], errors: [ message ])
  end
end
