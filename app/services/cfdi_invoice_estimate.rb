class CfdiInvoiceEstimate
  TAX_RATE = BigDecimal("0.16")
  MAX_TOTAL = BigDecimal("9999999999999999.99")
  MAX_QUANTITY = 2_147_483_647

  def self.call(invoice)
    raise ArgumentError, I18n.t("cfdi_invoices.estimate.not_editable") unless invoice.status_queued? || invoice.status_rejected?
    raise ArgumentError, I18n.t("cfdi_invoices.estimate.no_lines") if invoice.lines.empty?

    amounts = invoice.lines.map do |line|
      quantity = line.quantity_before_type_cast.to_s
      raw_price = line.unit_price_before_type_cast
      price = raw_price.is_a?(BigDecimal) ? raw_price.to_s("F") : raw_price.to_s
      unless quantity.match?(/\A[0-9]+\z/) && quantity.to_i.between?(1, MAX_QUANTITY) &&
             !raw_price.is_a?(Float) &&
             price.match?(/\A[0-9]+(?:\.[0-9]{1,2})?\z/) &&
             ServiceCatalogItem::TAX_OBJECTS.include?(line.tax_object)
        raise ArgumentError, I18n.t("cfdi_invoices.estimate.invalid_line")
      end

      unit_price = BigDecimal(price)
      raise ArgumentError, I18n.t("cfdi_invoices.estimate.invalid_line") if unit_price > ServiceCatalogItem::MAX_AMOUNT

      subtotal = unit_price * quantity.to_i
      tax = line.tax_object == "02" ? (subtotal * TAX_RATE).round(2, BigDecimal::ROUND_HALF_UP) : BigDecimal("0")
      { subtotal: subtotal, tax_amount: tax, total: subtotal + tax }
    end
    totals = amounts.each_with_object({ subtotal: 0.to_d, tax_amount: 0.to_d, total: 0.to_d }) do |line, sum|
      sum.each_key { |key| sum[key] += line.fetch(key) }
    end
    raise ArgumentError, I18n.t("cfdi_invoices.estimate.amount_exceeded") if totals.values.any? { |value| value > MAX_TOTAL }

    invoice.lines.zip(amounts).each { |line, values| line.assign_attributes(values) }
    invoice.assign_attributes(totals)
    invoice
  end
end
