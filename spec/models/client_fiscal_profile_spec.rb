require "rails_helper"

RSpec.describe ClientFiscalProfile, type: :model do
  subject { build(:client_fiscal_profile) }

  it { is_expected.to belong_to(:client) }
  it { is_expected.to validate_uniqueness_of(:client_id) }

  it "requiere los datos fiscales y solo los campos obligatorios del domicilio" do
    expect(subject).to be_valid
    %i[rfc legal_name tax_regime_code cfdi_use_code payment_method_code country_code state postal_code email].each do |attribute|
      profile = build(:client_fiscal_profile, attribute => nil)
      expect(profile).not_to be_valid
      expect(profile.errors[attribute]).to be_present
    end
  end

  it "fuerza la forma 99 para PPD y conserva la selección para PUE" do
    subject.assign_attributes(payment_method_code: "PPD", payment_form_code: "03")
    expect(subject).to be_valid
    expect(subject.payment_form_code).to eq("99")
    subject.assign_attributes(payment_method_code: "PUE", payment_form_code: "03")
    expect(subject).to be_valid
    expect(subject.payment_form_code).to eq("03")
    subject.payment_form_code = nil
    expect(subject).not_to be_valid
  end

  it "valida RFC, correo, claves y código postal mexicano sin perder ceros" do
    subject.rfc = " abc010101aa1 "
    expect(subject.rfc).to eq("ABC010101AA1")
    expect(subject.postal_code).to eq("01234")
    subject.assign_attributes(rfc: "incorrecto", email: "correo", tax_regime_code: "999", postal_code: "1234", state: "inexistente")
    expect(subject).not_to be_valid
    expect(subject.errors.attribute_names).to include(:rfc, :email, :tax_regime_code, :postal_code, :state)
  end

  it "admite estado y código postal extranjeros como texto" do
    subject.assign_attributes(country_code: "USA", state: "California", postal_code: "90210-1234")
    expect(subject).to be_valid
  end

  it "no valida compatibilidad entre régimen y uso CFDI" do
    subject.assign_attributes(tax_regime_code: "601", cfdi_use_code: "D01")
    expect(subject).to be_valid
  end
end
