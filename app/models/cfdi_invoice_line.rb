class CfdiInvoiceLine < ApplicationRecord
  belongs_to :cfdi_invoice, inverse_of: :lines
  belongs_to :service_catalog_item

  normalizes :description, with: lambda { |value|
    I18n.transliterate(value.scrub(""))
      .gsub(/\r\n?/, "\n")
      .gsub(/[^A-Za-z0-9 :.,()\-\n]/, " ")
      .gsub(/ +/, " ")
      .gsub(/ *\n */, "\n")
      .gsub(/\n{2,}/, "\n")
      .strip
  }

  validates :service_name, :sat_product_code, :sat_unit_code, :description, presence: true
  validates :tax_object, inclusion: { in: ServiceCatalogItem::TAX_OBJECTS }
  validates :quantity, numericality: { only_integer: true, greater_than: 0 }
  validates :unit_price, :subtotal, :tax_amount, :total, numericality: { greater_than_or_equal_to: 0 }
  validate :amounts_match
  validate :no_tax_for_non_taxable_object

  private

  def amounts_match
    return if [ quantity, unit_price, subtotal, tax_amount, total ].any?(&:nil?)

    errors.add(:subtotal, :invalid) unless subtotal == quantity * unit_price
    errors.add(:total, :invalid) unless total == subtotal + tax_amount
  end

  def no_tax_for_non_taxable_object
    errors.add(:tax_amount, :invalid) if tax_object == "01" && tax_amount.present? && !tax_amount.zero?
  end
end
