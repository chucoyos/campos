class YardStorageStartOverride < ApplicationRecord
  belongs_to :container
  belongs_to :created_by, class_name: "User"

  validates :started_on, :reason, presence: true
  validates :container_id, uniqueness: true
  validate :eligible_container, on: :create
  validate :admin_creator, on: :create
  validate :not_in_future
  before_update :prevent_modification
  before_destroy :prevent_modification

  private

  def eligible_container
    return if container && !container.with_master_bl? && !container.closed? &&
      container.current_yard_slot_id.present? && !container.movements.where(movement_type: "ingreso").exists?

    errors.add(:container, :invalid)
  end

  def not_in_future
    errors.add(:started_on, :invalid) if started_on && started_on > Time.zone.today
  end

  def admin_creator
    errors.add(:created_by, :invalid) unless created_by&.admin?
  end

  def prevent_modification
    errors.add(:base, :immutable)
    throw :abort
  end
end
