class ClientServiceRate < ApplicationRecord
  belongs_to :client
  belongs_to :service_catalog_item

  validates :service_catalog_item_id, uniqueness: { scope: :client_id }
  validates :amount, numericality: { greater_than_or_equal_to: 0, less_than_or_equal_to: ServiceCatalogItem::MAX_AMOUNT }, allow_nil: true
  validates :grace_days, numericality: { only_integer: true, greater_than_or_equal_to: 0 }, allow_nil: true
  validate :has_override
  validate :grace_only_for_storage

  private

  def has_override
    errors.add(:base, :blank) if amount.nil? && grace_days.nil?
  end

  def grace_only_for_storage
    errors.add(:grace_days, :invalid) if grace_days.present? && !service_catalog_item&.storage?
  end
end
