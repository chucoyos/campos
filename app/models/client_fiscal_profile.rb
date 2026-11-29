class ClientFiscalProfile < ApplicationRecord
  belongs_to :client

  normalizes :rfc, with: ->(value) { value.strip.upcase }
  normalizes :legal_name, :state, :postal_code, :email, :street, :neighborhood,
    :exterior_number, :interior_number, :municipality, with: ->(value) { value.strip.presence }

  before_validation :apply_payment_method

  validates :client_id, uniqueness: true
  validates :rfc, :legal_name, :tax_regime_code, :cfdi_use_code, :payment_form_code, :payment_method_code,
    :country_code, :state, :postal_code, :email, presence: true
  validates :rfc, format: { with: /\A[A-ZÑ&]{3,4}[0-9]{6}[A-Z0-9]{3}\z/ }, allow_blank: true
  validates :email, format: { with: URI::MailTo::EMAIL_REGEXP }, allow_blank: true
  validates :tax_regime_code, inclusion: { in: ClientFiscalCatalog::TAX_REGIMES.keys }
  validates :cfdi_use_code, inclusion: { in: ClientFiscalCatalog::CFDI_USES.keys }
  validates :payment_form_code, inclusion: { in: ClientFiscalCatalog::PAYMENT_FORMS.keys }
  validates :payment_method_code, inclusion: { in: ClientFiscalCatalog::PAYMENT_METHODS.keys }
  validates :country_code, inclusion: { in: ClientFiscalCatalog::COUNTRIES.keys }
  validates :state, inclusion: { in: ClientFiscalCatalog::MEXICAN_STATES.keys }, if: :mexico?
  validates :postal_code, format: { with: /\A[0-9]{5}\z/ }, if: :mexico?, allow_blank: true
  validates :rfc, :legal_name, :state, :postal_code, :email, :street, :neighborhood,
    :exterior_number, :interior_number, :municipality, length: { maximum: 255 }

  def mexico? = country_code == "MEX"

  private

  def apply_payment_method
    self.payment_form_code = ClientFiscalCatalog.payment_form_for(payment_method_code, payment_form_code)
  end
end
