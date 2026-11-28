require "prawn"
require "rqrcode"

class GeneralCargoReceiptPassPdf
  include PdfDocumentStyle

  def initialize(pass, gate_url:)
    @pass = pass
    @gate_url = gate_url
  end

  def render
    pdf = Prawn::Document.new(page_size: "LETTER", margin: 40)
    draw_pdf_header(pdf, title: I18n.t("general_receipts.pass_title"),
      subtitle: I18n.t("general_receipts.number", number: @pass.general_cargo_receipt_id))
    rows = [
      [ Client.model_name.human, @pass.general_cargo_receipt.cargo_manifest.client.name ],
      [ MovementPassVehicle.human_attribute_name(:operator_name), @pass.operator_name ],
      [ MovementPassVehicle.human_attribute_name(:plate), @pass.plate ],
      [ MovementPassVehicle.human_attribute_name(:economic_number), @pass.economic_number.presence || "-" ],
      [ MovementPassVehicle.human_attribute_name(:unit_type), I18n.t("movement_passes.unit_types.#{@pass.unit_type}") ],
      [ I18n.t("movement_passes.pdf.expires_at"), I18n.l(@pass.expires_at.in_time_zone, format: :long) ]
    ]
    draw_pdf_table(pdf, rows, widths: [ 0.32, 0.68 ], font_size: 10)
    pdf.move_down 8
    pdf.text pdf_safe(I18n.t("general_receipts.pass_hint")), size: 9
    pdf.move_down 20
    size = 220
    pdf.start_new_page if pdf.cursor < size + 25
    modules = RQRCode::QRCode.new(@gate_url, level: :m).modules
    cell = size.to_f / (modules.size + 8)
    left = (pdf.bounds.width - size) / 2
    top = pdf.cursor
    pdf.fill_color "FFFFFF"
    pdf.fill_rectangle [ left, top ], size, size
    pdf.fill_color "000000"
    modules.each_with_index do |row, y|
      row.each_with_index do |dark, x|
        pdf.fill_rectangle [ left + ((x + 4) * cell), top - ((y + 4) * cell) ], cell, cell if dark
      end
    end
    pdf.move_cursor_to top - size - 8
    pdf.text pdf_safe(@pass.token), align: :center, size: 9
    pdf.render
  end
end
