require "rails_helper"

RSpec.describe ServiceCatalogItem do
  it "inicializa los servicios sin reemplazar tarifas existentes" do
    item = described_class.find_by!(kind: "storage")
    item.update!(amount: 250, grace_days: 3, active: false)
    described_class.install_defaults!
    expect(item.reload).to have_attributes(amount: 250, grace_days: 3, active: false)
    expect(described_class.where(kind: described_class::KINDS).count).to eq(5)
  end
end
