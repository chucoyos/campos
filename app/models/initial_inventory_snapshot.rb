class InitialInventorySnapshot < ApplicationRecord
  belongs_to :record, polymorphic: true
  belongs_to :created_by, class_name: "User"

  validates :record_type, inclusion: { in: %w[MasterBl Container CargoManifest CargoItem] }
  validates :record_id, uniqueness: { scope: :record_type }
  validate :admin_creator
  validate :source_date_not_in_future

  private

  def admin_creator
    errors.add(:created_by, :invalid) unless created_by&.admin?
  end

  def source_date_not_in_future
    errors.add(:source_date, :invalid) if source_date && source_date > Time.zone.today
  end
end
