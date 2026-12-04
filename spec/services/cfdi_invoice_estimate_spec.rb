require "rails_helper"

RSpec.describe CfdiInvoiceEstimate do
  let(:invoice) { CfdiInvoice.new(client: create(:client), created_by: create(:user, :admin)) }
  let(:service) { ServiceCatalogItem.find_by!(kind: "truck_to_yard") }

  def add_line(quantity:, price:, tax_object:)
    invoice.lines.build(service_catalog_item: service, service_name: service.name, description: "Servicio",
                        sat_product_code: service.sat_product_code, sat_unit_code: service.sat_unit_code,
                        tax_object: tax_object, quantity: quantity, unit_price: price)
  end

  it "calcula el IVA por concepto y suma los importes redondeados" do
    first = add_line(quantity: 3, price: "100.00", tax_object: "02")
    second = add_line(quantity: 1, price: "10.00", tax_object: "01")
    described_class.call(invoice)

    expect(first).to have_attributes(subtotal: 300, tax_amount: 48, total: 348)
    expect(second).to have_attributes(subtotal: 10, tax_amount: 0, total: 10)
    expect(invoice).to have_attributes(subtotal: 310, tax_amount: 48, total: 358)
    expect(invoice).to be_valid
  end

  it "evita diferencias al sumar conceptos con IVA menor a un centavo" do
    2.times { add_line(quantity: 1, price: "0.03", tax_object: "02") }
    described_class.call(invoice)

    expect(invoice).to have_attributes(subtotal: BigDecimal("0.06"), tax_amount: 0, total: BigDecimal("0.06"))
    expect(invoice.lines.map(&:tax_amount)).to eq([ 0, 0 ])
  end

  it "redondea cada concepto al centavo más cercano" do
    line = add_line(quantity: 1, price: "0.03", tax_object: "02")
    described_class.call(invoice)
    expect(line.tax_amount).to eq(0)

    line.unit_price = BigDecimal("0.04")
    described_class.call(invoice)
    expect(line.tax_amount).to eq(BigDecimal("0.01"))
  end

  it "rechaza cantidades y precios inválidos sin redondearlos silenciosamente" do
    line = add_line(quantity: "1.5", price: "100", tax_object: "02")
    expect { described_class.call(invoice) }.to raise_error(ArgumentError)
    line.quantity = "1"
    line.unit_price = "1.001"
    expect { described_class.call(invoice) }.to raise_error(ArgumentError)
    line.unit_price = "-1"
    expect { described_class.call(invoice) }.to raise_error(ArgumentError)
    line.unit_price = 0.1
    expect { described_class.call(invoice) }.to raise_error(ArgumentError)
  end

  it "rechaza importes fuera del límite de persistencia" do
    add_line(quantity: 2_147_483_647, price: "9999999999.99", tax_object: "02")
    expect { described_class.call(invoice) }.to raise_error(ArgumentError, I18n.t("cfdi_invoices.estimate.amount_exceeded"))
  end

  it "no modifica proformas reclamadas para emisión" do
    add_line(quantity: 1, price: "100", tax_object: "02")
    invoice.claim
    expect { described_class.call(invoice) }.to raise_error(ArgumentError, I18n.t("cfdi_invoices.estimate.not_editable"))
  end
end
