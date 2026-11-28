class GeneralCargoReceipt < ApplicationRecord
  include AASM

  STREAM = "general_cargo_receipts".freeze

  belongs_to :cargo_manifest
  belongs_to :confirmed_by, class_name: "User", optional: true
  has_many :passes, class_name: "GeneralCargoReceiptPass", dependent: :restrict_with_error
  has_many :discrepancies, class_name: "GeneralCargoReceiptDiscrepancy", dependent: :restrict_with_error
  has_many :events, class_name: "GeneralCargoReceiptEvent", dependent: :restrict_with_error
  has_many_attached :entry_photos
  has_many_attached :exit_photos

  validates :cargo_manifest_id, uniqueness: true
  validate :general_cargo_only
  after_commit -> { Turbo::StreamsChannel.broadcast_refresh_to(STREAM) }

  aasm column: :status, whiny_persistence: true do
    state :pending, initial: true
    state :in_yard
    state :confirmed
    state :completed

    event :arrive do
      transitions from: :pending, to: :in_yard
    end
    event :confirm do
      transitions from: :in_yard, to: :confirmed, guard: :ready_to_confirm?
    end
    event :finish do
      transitions from: :confirmed, to: :completed
    end
  end

  def ready_to_confirm?
    !adjustment_pending? && discrepancies.where(resolved_at: nil).none? &&
      cargo_manifest.cargo_items.exists? && cargo_manifest.cargo_items.where.not(status: "stored").none?
  end

  private

  def general_cargo_only
    errors.add(:cargo_manifest, :invalid) unless cargo_manifest&.general_cargo? && cargo_manifest.general_receipt_required?
  end
end
