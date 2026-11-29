class YardServiceCharge < ApplicationRecord
  belongs_to :container_movement
  belongs_to :container
  belongs_to :client
  belongs_to :service_catalog_item
  belongs_to :yard_storage_start_override, optional: true
  belongs_to :storage_entry_movement, class_name: "ContainerMovement", optional: true

  validates :kind, inclusion: { in: ServiceCatalogItem::KINDS }
  validates :kind, uniqueness: { scope: :container_movement_id }
  validates :service_code, :service_name, :currency, :sat_product_code, :sat_unit_code, :tax_object, presence: true
  validates :unit_amount, :amount, numericality: { greater_than_or_equal_to: 0 }
  validates :quantity, numericality: { only_integer: true, greater_than: 0 }

  before_update :prevent_modification
  before_destroy :prevent_modification

  private

  def prevent_modification
    errors.add(:base, :immutable)
    throw :abort
  end
end
