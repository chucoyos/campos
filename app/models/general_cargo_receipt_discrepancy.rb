class GeneralCargoReceiptDiscrepancy < ApplicationRecord
  belongs_to :general_cargo_receipt
  belongs_to :cargo_item, optional: true
  belongs_to :reported_by, class_name: "User"
  belongs_to :resolved_by, class_name: "User", optional: true

  validates :reason, presence: true
  scope :open, -> { where(resolved_at: nil) }
end
