class CargoManifest < ApplicationRecord
  include AASM

  belongs_to :client
  belongs_to :container, optional: true
  has_many :cargo_items, dependent: :destroy
  has_one :initial_inventory_snapshot, as: :record, dependent: :destroy
  has_many :events, class_name: "CargoManifestEvent", dependent: :delete_all
  has_one :general_cargo_receipt, dependent: :restrict_with_error
  has_many_attached :opening_photos
  has_many_attached :deconsolidation_photos
  has_many_attached :empty_photos

  aasm column: :status, whiny_persistence: true do
    state :draft, initial: true
    state :confirmed

    event :confirm, before: -> { self.confirmed_at = Time.current } do
      transitions from: :draft, to: :confirmed, guard: :cargo_items_present?, after: -> { record_event("confirm", "draft", "confirmed") }
    end

    event :reopen, before: -> { self.confirmed_at = nil } do
      transitions from: :confirmed, to: :draft, guard: :without_dispatch_allocations?,
        after: -> { record_event("reopen", "confirmed", "draft") }
    end
  end

  validates :container_id, uniqueness: true, allow_nil: true
  validate :container_matches_client
  validate :general_stage_photos
  validate :general_imo_only_for_general_cargo

  before_validation :clear_general_imo_for_container, if: :will_save_change_to_container_id?

  scope :with_items_count, -> {
    select("cargo_manifests.*, (SELECT COUNT(*) FROM cargo_items WHERE cargo_items.cargo_manifest_id = cargo_manifests.id) AS items_count")
  }
  scope :for_client, ->(client_id) { where(client_id: client_id) }

  def general_cargo? = container_id.nil? && !(association(:container).loaded? && association(:container).target&.new_record?)
  def imo? = general_cargo? ? general_imo? : container.imo?
  def requires_general_receipt? = general_cargo? && general_receipt_required?

  def ready_for_dispatch?
    !requires_general_receipt? || general_cargo_receipt&.status.in?(%w[confirmed completed])
  end

  def confirm_by!(user) = fire_locked(:confirm!, user)

  def reopen_by!(user) = fire_locked(:reopen!, user)

  def stage_photos_zip_name(section, photos)
    digest = Digest::SHA256.hexdigest(photos.map(&:id).sort.join(","))
    "carga-general-#{id}-#{section}-#{digest}.zip"
  end

  def ready_stage_photos_zip(section)
    photos = public_send(:"#{section}_photos_attachments").order(:id).to_a
    return if photos.empty?

    ActiveStorage::Blob.where(filename: stage_photos_zip_name(section, photos), content_type: "application/zip")
      .where(created_at: ContainerPhotosZipJob::LINK_TTL.ago..).order(created_at: :desc).first
  end

  private

  def clear_general_imo_for_container
    self.general_imo = false if !general_cargo? && !will_save_change_to_general_imo?
  end

  def general_imo_only_for_general_cargo
    errors.add(:general_imo, :invalid) if !general_cargo? && general_imo?
  end

  def fire_locked(event, user)
    with_lock do
      @audit_user = user
      public_send(event)
    end
  end

  def cargo_items_present? = cargo_items.exists?

  def without_dispatch_allocations?
    !general_cargo_receipt && !CargoDispatchAllocation.joins(:cargo_item).where(cargo_items: { cargo_manifest_id: id }).exists?
  end

  def record_event(event, from, to)
    events.build(user: @audit_user, event: event, from_status: from, to_status: to, created_at: Time.current)
  end

  def container_matches_client
    return unless container

    errors.add(:container, :wrong_client) unless container.master_bl&.client_id == client_id
  end

  def general_stage_photos
    Container::PHOTO_SECTIONS.each do |section|
      attribute = :"#{section}_photos"
      next unless attachment_changes.key?(attribute.to_s) || will_save_change_to_container_id? || association(:container).target&.new_record?

      photos = public_send(attribute)
      errors.add(attribute, :invalid) if container.present? && photos.attached?
      photos.each do |photo|
        errors.add(attribute, :invalid_type, filename: photo.filename) unless Container::PHOTO_CONTENT_TYPES.include?(photo.blob.content_type)
        errors.add(attribute, :too_large, filename: photo.filename, max: Container::PHOTO_MAX_SIZE / 1.megabyte) if photo.blob.byte_size > Container::PHOTO_MAX_SIZE
      end
    end
  end
end
