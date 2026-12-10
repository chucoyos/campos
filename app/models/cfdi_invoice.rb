class CfdiInvoice < ApplicationRecord
  include AASM

  UUID_FORMAT = /\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/i
  CANCELLATION_MOTIVES = %w[01 02 03 04].freeze

  attr_accessor :provider_confirmation_verified

  belongs_to :client
  belongs_to :created_by, class_name: "User"
  has_many :lines, class_name: "CfdiInvoiceLine", inverse_of: :cfdi_invoice, dependent: :restrict_with_error
  has_many :operations, class_name: "CfdiInvoiceOperation", inverse_of: :cfdi_invoice, dependent: :restrict_with_error
  has_many :events, class_name: "CfdiInvoiceEvent", inverse_of: :cfdi_invoice, dependent: :restrict_with_error
  has_one_attached :xml_file
  has_one_attached :pdf_file

  normalizes :uuid, with: ->(value) { value.strip.downcase.presence }

  enum :status, { queued: "queued", processing: "processing", uncertain: "uncertain",
                  rejected: "rejected", issued: "issued", cancel_pending: "cancel_pending",
                  cancelled: "cancelled" }, prefix: true

  scope :issuing_for, lambda { |user_id|
    requested = CfdiInvoiceEvent.where(kind: "issue_requested", actor_id: user_id).select(:cfdi_invoice_id)
    verifying = CfdiInvoiceEvent.where(kind: "issue_verify_started").select(:cfdi_invoice_id)
    timed_out = CfdiInvoiceEvent.where(kind: "issue_verify_timeout").select(:cfdi_invoice_id)
    where(id: requested, status: %w[queued processing]).or(
      where(id: requested, status: "uncertain").where(id: verifying).where.not(id: timed_out)
    )
  }
  scope :cancelling_for, lambda { |user_id|
    requested = CfdiInvoiceEvent.where(kind: "cancel_requested", actor_id: user_id).select(:cfdi_invoice_id)
    active_operations = CfdiInvoiceOperation.where(kind: :cancel, status: %i[pending processing])
                                           .select(:cfdi_invoice_id)
    where(id: requested, status: :cancel_pending).where(id: active_operations)
  }

  after_commit :broadcast_issue_progress

  validates :currency, inclusion: { in: %w[MXN] }
  validates :subtotal, :tax_amount, :total, numericality: { greater_than_or_equal_to: 0 }
  validates :uuid, uniqueness: true, allow_nil: true
  validates :uuid, format: { with: UUID_FORMAT }, allow_nil: true
  validates :uuid, presence: true, if: -> { status_issued? || status_cancel_pending? || status_cancelled? }
  validates :cancellation_motive, inclusion: { in: CANCELLATION_MOTIVES }, allow_nil: true
  validates :replacement_uuid, format: { with: UUID_FORMAT }, allow_nil: true
  validate :replacement_uuid_matches_motive
  validate :total_matches_components

  aasm column: :status, enum: true, whiny_persistence: true do
    state :queued, initial: true
    state :processing
    state :uncertain
    state :rejected
    state :issued
    state :cancel_pending
    state :cancelled

    event :claim do
      transitions from: :queued, to: :processing
    end

    event :mark_uncertain do
      transitions from: :processing, to: :uncertain
    end

    event :reject do
      transitions from: :processing, to: :rejected
    end

    event :reject_pending do
      transitions from: :queued, to: :rejected
    end

    event :reject_uncertain do
      transitions from: :uncertain, to: :rejected
    end

    event :confirm_issue do
      transitions from: [ :processing, :uncertain ], to: :issued, guard: :verified_confirmation?
    end

    event :retry_rejected do
      transitions from: :rejected, to: :queued
    end

    event :request_cancellation do
      transitions from: :issued, to: :cancel_pending
    end

    event :reject_cancellation do
      transitions from: :cancel_pending, to: :issued
    end

    event :confirm_cancellation do
      transitions from: :cancel_pending, to: :cancelled
    end
  end

  def emailable?
    status_issued? || status_cancelled?
  end

  private

  def broadcast_issue_progress
    requester_id = events.where(kind: "issue_requested").order(:id).last&.actor_id
    if requester_id
      Turbo::StreamsChannel.broadcast_replace_to(
        [ "cfdi_issue", requester_id ],
        target: "cfdi_issue_progress",
        partial: "cfdi_invoices/issue_progress",
        locals: { invoices: CfdiInvoice.issuing_for(requester_id).order(:id) }
      )
    end
    broadcast_cancellation_progress
    broadcast_status if saved_change_to_status?
  rescue StandardError, LoadError => error
    # Los broadcasts son informativos: un fallo aquí no debe dejar la factura atascada en processing.
    Rails.logger.error("[CfdiInvoice] broadcast de progreso falló: #{error.class}: #{error.message}")
  end

  def broadcast_cancellation_progress
    requester_id = events.where(kind: "cancel_requested").order(:id).last&.actor_id
    return unless requester_id

    Turbo::StreamsChannel.broadcast_replace_to(
      [ "cfdi_cancel", requester_id ],
      target: "cfdi_cancel_progress",
      partial: "cfdi_invoices/cancel_progress",
      locals: { invoices: CfdiInvoice.cancelling_for(requester_id).order(:id) }
    )
  end

  def broadcast_status
    Turbo::StreamsChannel.broadcast_replace_to(
      "cfdi_invoice", id,
      target: "cfdi_invoice_status",
      partial: "cfdi_invoices/live_status",
      locals: { invoice: self, issue_requested: events.exists?(kind: "issue_requested") }
    )
  end

  def verified_confirmation? = provider_confirmation_verified == true && uuid.present? && UUID_FORMAT.match?(uuid)

  def total_matches_components
    return if subtotal.nil? || tax_amount.nil? || total.nil?
    errors.add(:total, :invalid) unless total == subtotal + tax_amount
  end

  def replacement_uuid_matches_motive
    if cancellation_motive.blank?
      errors.add(:replacement_uuid, :invalid) if replacement_uuid.present?
      return
    end

    if cancellation_motive == "01" && replacement_uuid.blank?
      errors.add(:replacement_uuid, :blank)
    elsif cancellation_motive != "01" && replacement_uuid.present?
      errors.add(:replacement_uuid, :invalid)
    end
  end
end
