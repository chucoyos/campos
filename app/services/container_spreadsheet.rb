require "cgi"

# Genera la plantilla de Excel para cargar contenedores de un MBL.
class ContainerSpreadsheet
  CONTENT_TYPE = "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet".freeze
  CONTAINER_LIST_NAME = "ListaContenedoresMBL".freeze

  def self.template(master_bl: nil)
    new.template(master_bl: master_bl)
  end

  def template(master_bl: nil)
    package = Axlsx::Package.new
    workbook = package.workbook
    header = CargoItemSpreadsheet.header_style(workbook)

    workbook.add_worksheet(name: I18n.t("container_import.sheet")) do |sheet|
      sheet.add_row [ Container.human_attribute_name(:number), Container.human_attribute_name(:size),
                      Container.human_attribute_name(:container_type), Container.human_attribute_name(:category),
                      Container.human_attribute_name(:imo) ], style: header, height: CargoItemSpreadsheet::HEADER_HEIGHT
      sheet.column_widths 20, 12, 16, 16, 14
      sheet.add_data_validation("A2:A#{ContainerImporter::MAX_ROWS + 1}", type: :custom, formula1: CGI.escapeHTML(number_validation),
        allowBlank: false, showErrorMessage: true, errorTitle: Container.human_attribute_name(:number),
        error: I18n.t("container_import.invalid_number"))
      sheet.add_data_validation("B2:B#{ContainerImporter::MAX_ROWS + 1}", type: :list, formula1: "\"#{Container::SIZES.join(',')}\"", showErrorMessage: true)
      sheet.add_data_validation("C2:C#{ContainerImporter::MAX_ROWS + 1}", type: :list, formula1: "\"#{type_labels.join(',')}\"", showErrorMessage: true)
      sheet.add_data_validation("D2:D#{ContainerImporter::MAX_ROWS + 1}", type: :list, formula1: "\"#{category_labels.join(',')}\"", showErrorMessage: true)
      sheet.add_data_validation("E2:E#{ContainerImporter::MAX_ROWS + 1}", type: :list,
        formula1: "\"#{I18n.t('cargo_import.yes')},#{I18n.t('cargo_import.no')}\"", allowBlank: true, showErrorMessage: true)
    end

    CargoItemSpreadsheet.new.add_sheets(workbook, container_column: true, instructions: false,
      container_list: CONTAINER_LIST_NAME, header_style: header)
    add_container_list(workbook, master_bl)

    workbook.add_worksheet(name: I18n.t("container_import.instructions_sheet")) do |sheet|
      I18n.t("container_import.instructions").each { |line| sheet.add_row [ line ] }
      I18n.t("cargo_import.instructions").each { |line| sheet.add_row [ line ] }
      sheet.column_widths 100
    end

    package.to_stream.read
  end

  private

  def number_validation
    letters = "CODE(UPPER(MID(A2,ROW($1:$4),1)))"
    digits = "CODE(MID(A2,ROW($5:$11),1))"
    "IFERROR(AND(LEN(A2)=11,SUMPRODUCT(--(#{letters}>=65),--(#{letters}<=90))=4," \
      "SUMPRODUCT(--(#{digits}>=48),--(#{digits}<=57))=7),FALSE)"
  end

  def add_container_list(workbook, master_bl)
    existing_numbers = master_bl ? master_bl.containers.order(:number).distinct.pluck(:number) : []
    sheet_name = I18n.t("container_import.available_sheet")
    source_name = I18n.t("container_import.sheet").gsub("'", "''")
    escaped_sheet_name = sheet_name.gsub("'", "''")
    workbook.add_worksheet(name: sheet_name) do |sheet|
      sheet.add_row [ Container.human_attribute_name(:number) ]
      existing_numbers.each { |number| sheet.add_row [ number ], types: [ :string ] }
      (2..ContainerImporter::MAX_ROWS + 1).each do |row|
        source = "'#{source_name}'!A#{row}"
        sheet.add_row [ "=IF(#{source}=\"\",\"\",#{source})" ], escape_formulas: false
      end
      sheet.column_widths 25
    end

    source_range = "'#{source_name}'!$A$2:$A$#{ContainerImporter::MAX_ROWS + 1}"
    last_new_row = "IFERROR(LOOKUP(2,1/(#{source_range}<>\"\"),ROW(#{source_range}))-1,0)"
    height = "MAX(1,#{existing_numbers.size}+#{last_new_row})"
    reference = "'#{escaped_sheet_name}'!$A$2:INDEX('#{escaped_sheet_name}'!$A:$A,#{height}+1)"
    workbook.add_defined_name(CGI.escapeHTML(reference), name: CONTAINER_LIST_NAME)
  end

  def type_labels
    Container.container_types.keys.map { |type| I18n.t("containers.types.#{type}") }
  end

  def category_labels
    Container.categories.keys.map { |category| I18n.t("containers.categories.#{category}") }
  end
end
