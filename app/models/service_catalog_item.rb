class ServiceCatalogItem < ApplicationRecord
  KINDS = %w[truck_to_yard yard_to_truck truck_to_truck rehandle storage].freeze
  SAT_PRODUCTS = { "81141601" => "Logística" }.freeze
  SAT_UNITS = { "E48" => "Unidad de servicio" }.freeze
  TAX_OBJECTS = %w[01 02].freeze
  MAX_AMOUNT = BigDecimal("9999999999.99")
  DEFAULTS = [
    { code: "camion_piso", name: "Camión-piso", kind: "truck_to_yard" },
    { code: "piso_camion", name: "Piso-camión", kind: "yard_to_truck" },
    { code: "camion_camion", name: "Camión-camión", kind: "truck_to_truck" },
    { code: "reacomodo", name: "Reacomodo", kind: "rehandle" },
    { code: "almacenaje", name: "Almacenaje", kind: "storage", grace_days: 7 }
  ].freeze

  def self.install_defaults!
    DEFAULTS.each do |attributes|
      find_or_create_by!(kind: attributes.fetch(:kind)) do |item|
        item.assign_attributes(attributes.merge(amount: 100, currency: "MXN", active: true,
                                                 sat_product_code: "81141601", sat_unit_code: "E48", tax_object: "02"))
      end
    end
  end

  has_many :client_service_rates, dependent: :restrict_with_error
  has_many :yard_service_charges, dependent: :restrict_with_error

  normalizes :code, with: ->(value) { value.strip.downcase }
  normalizes :name, with: ->(value) { value.strip }

  validates :code, presence: true, uniqueness: true, format: { with: /\A[a-z][a-z0-9_]*\z/ }
  validates :name, presence: true
  validates :kind, inclusion: { in: KINDS }, uniqueness: true, allow_nil: true
  validates :amount, numericality: { greater_than_or_equal_to: 0, less_than_or_equal_to: MAX_AMOUNT }
  validates :currency, inclusion: { in: %w[MXN] }
  validates :sat_product_code, inclusion: { in: SAT_PRODUCTS.keys }
  validates :sat_unit_code, inclusion: { in: SAT_UNITS.keys }
  validates :tax_object, inclusion: { in: TAX_OBJECTS }
  validates :grace_days, numericality: { only_integer: true, greater_than_or_equal_to: 0 }, if: :storage?
  validates :grace_days, absence: true, unless: :storage?
  validate :kind_unchanged, on: :update

  scope :active, -> { where(active: true) }

  def storage? = kind == "storage"

  private

  def kind_unchanged
    errors.add(:kind, :immutable) if will_save_change_to_kind?
  end
end
