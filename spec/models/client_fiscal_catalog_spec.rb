require "rails_helper"

RSpec.describe ClientFiscalCatalog do
  it "asigna la forma por definir al pago diferido o en parcialidades" do
    expect(described_class.payment_form_for("PPD", "03")).to eq("99")
    expect(described_class.payment_form_for("PPD", nil)).to eq("99")
    expect(described_class.payment_form_for("PUE", "03")).to eq("03")
  end
end
