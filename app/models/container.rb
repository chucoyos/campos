class Container < ApplicationRecord
  include AASM

  NUMBER_FORMAT = /\A[A-Z]{4}\d{7}\z/
  NUMBER_PATTERN = "[A-Za-z]{4}[0-9]{7}".freeze
  SIZES = [ 20, 40 ].freeze
  # Sin MBL (solo resguardo) el contenedor nace lleno o vacío y su estado no cambia.
  STANDALONE_STATUSES = %w[lleno vacio].freeze

  PHOTO_SECTIONS = %w[opening deconsolidation empty].freeze
  PHOTO_CONTENT_TYPES = %w[image/jpeg image/png image/webp].freeze
  PHOTO_MAX_SIZE = 10.megabytes
  MAX_PHOTOS_PER_UPLOAD = 30

  belongs_to :master_bl, optional: true
  # Cliente propietario de un contenedor de resguardo (sin MBL).
  belongs_to :client, optional: true
  belongs_to :current_yard_slot, class_name: "YardSlot", optional: true
  has_one :cargo_manifest, dependent: :restrict_with_error
  has_one :initial_inventory_snapshot, as: :record, dependent: :destroy
  has_many :assignments, class_name: "ContainerAssignment", dependent: :restrict_with_error
  has_many :cargo_dispatch_instruction_containers, dependent: :restrict_with_error
  has_many :movement_passes, dependent: :restrict_with_error
  has_many :movements, class_name: "ContainerMovement", dependent: :restrict_with_error
  has_many :yard_service_charges, dependent: :restrict_with_error
  has_one :yard_storage_start_override, dependent: :restrict_with_error

  # Un contenedor cerrado terminó su ciclo (salió del patio); si regresa se crea una instancia nueva.
  scope :active, -> { where(closed_at: nil) }

  has_many :work_orders, dependent: :restrict_with_error
  has_many :rehandling_requests, dependent: :restrict_with_error
  has_many :movement_plans, dependent: :restrict_with_error
  has_one :deconsolidation_record, class_name: "Deconsolidation", dependent: :restrict_with_error

  has_many_attached :opening_photos
  has_many_attached :deconsolidation_photos
  has_many_attached :empty_photos

  enum :container_type, {
    standard: "standard",
    hq: "hq",
    fr: "fr",
    rz: "rz",
    ot: "ot",
    tk: "tk"
  }, validate: true

  enum :category, {
    imp: "imp",
    exp: "exp",
    not_applicable: "n/a",
    empty: "empty"
  }, validate: { allow_nil: true }

  normalizes :number, with: ->(number) { number.gsub(/[\s-]/, "").upcase }

  validates :number, presence: true, format: { with: NUMBER_FORMAT, allow_blank: true }
  validates :number, uniqueness: { conditions: -> { active }, message: :taken_active }, unless: :closed?
  validates :size, inclusion: { in: SIZES }
  validates :category, presence: true, if: -> { new_record? || will_save_change_to_category? || category_in_database.present? }
  validates :status, inclusion: { in: STANDALONE_STATUSES }, unless: :with_master_bl?
  validates :client, presence: true, on: :create, unless: :with_master_bl?
  validate :master_bl_presence_unchanged, on: :update
  validate :photos_are_valid_images

  before_validation :start_at_activo, on: :create, if: :with_master_bl?
  after_update_commit :broadcast_imo_change, if: :saved_change_to_imo?

  aasm column: :status, whiny_persistence: true do
    state :activo, initial: true
    state :lleno
    state :vacio
    state :entregado

    event :llenar do
      transitions from: :activo, to: :lleno, guard: :with_master_bl?
    end

    event :vaciar do
      transitions from: :lleno, to: :vacio, guard: :with_master_bl?
    end

    event :entregar do
      transitions from: :vacio, to: :entregado, guard: :with_master_bl?
    end
  end

  # La validación no cubre dos altas simultáneas; el índice único parcial las rechaza y se reporta igual.
  def save(**)
    super
  rescue ActiveRecord::RecordNotUnique
    errors.add(:number, :taken_active)
    false
  end

  def closed? = closed_at.present?

  def close_cycle!(at: Time.current) = update_column(:closed_at, at)

  def owner_client_id = master_bl&.client_id || client_id

  def pending_placement?
    work_orders.exists?(status: "pendiente")
  end

  def declare_load_status!(value)
    raise ArgumentError, "Load status can only be declared for standalone containers" if with_master_bl?
    raise ArgumentError, "Invalid standalone load status" unless STANDALONE_STATUSES.include?(value)

    update!(status: value)
  end

  # Corrección manual (solo admin): no dispara eventos AASM. Sin MBL solo admite lleno/vacio; activo y entregado exigen estar fuera del patio.
  def correct_status(value)
    value = value.to_s
    return true if value.blank? || value == status

    if allowed_statuses.exclude?(value)
      errors.add(:status, :invalid)
    elsif %w[activo entregado].include?(value) && current_yard_slot_id.present?
      errors.add(:status, :in_yard)
    else
      update_column(:status, value)
      return true
    end
    false
  end

  def allowed_statuses
    with_master_bl? ? Container.aasm.states.map { |state| state.name.to_s } : STANDALONE_STATUSES
  end

  def photos_zip_name(section)
    "#{number}_#{I18n.t("containers.photos.#{section}").parameterize}.zip"
  end

  # ZIP vigente (menos de 1 hora y sin fotos nuevas posteriores), para reconstruir el enlace al volver a la vista.
  def ready_photos_zip(section, ttl: 1.hour)
    blob = ActiveStorage::Blob.where(filename: photos_zip_name(section), content_type: "application/zip")
                              .where(created_at: ttl.ago..).order(created_at: :desc).first
    return unless blob

    newest_photo = public_send(:"#{section}_photos_attachments").maximum(:created_at)
    blob if newest_photo && newest_photo <= blob.created_at
  end

  def with_master_bl?
    master_bl_id.present?
  end

  private

  def broadcast_imo_change
    Turbo::StreamsChannel.broadcast_refresh_to(WorkOrder::STREAM)
    Turbo::StreamsChannel.broadcast_refresh_to(CargoDispatchTrip::STREAM)
  end

  def photos_are_valid_images
    PHOTO_SECTIONS.each do |section|
      attribute = :"#{section}_photos"
      public_send(attribute).each do |photo|
        errors.add(attribute, :invalid_type, filename: photo.filename) unless PHOTO_CONTENT_TYPES.include?(photo.blob.content_type)
        errors.add(attribute, :too_large, filename: photo.filename, max: PHOTO_MAX_SIZE / 1.megabyte) if photo.blob.byte_size > PHOTO_MAX_SIZE
      end
    end
  end

  def start_at_activo
    self.status = "activo"
  end

  def master_bl_presence_unchanged
    return unless master_bl_id_changed? && master_bl_id_was.present? != master_bl_id.present?

    errors.add(:master_bl_id, :unchangeable)
  end
end
