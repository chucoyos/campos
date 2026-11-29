FactoryBot.define do
  factory :client_fiscal_profile do
    client
    rfc { "ABC010101AA1" }
    legal_name { "Empresa Ejemplo" }
    tax_regime_code { "601" }
    cfdi_use_code { "G03" }
    payment_form_code { "03" }
    payment_method_code { "PUE" }
    country_code { "MEX" }
    state { "VER" }
    postal_code { "01234" }
    email { "facturacion@example.com" }
  end
end
