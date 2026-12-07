class CfdiInvoice < ApplicationRecord
  include AASM

  UUID_FORMAT = /\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/i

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
                  rejected: "rejected", issued: "issued" }, prefix: true

  scope :issuing_for, lambda { |user_id|
    requested = CfdiInvoiceEvent.where(kind: "issue_requested", actor_id: user_id).select(:cfdi_invoice_id)
    verifying = CfdiInvoiceEvent.where(kind: "issue_verify_started").select(:cfdi_invoice_id)
    timed_out = CfdiInvoiceEvent.where(kind: "issue_verify_timeout").select(:cfdi_invoice_id)
    where(id: requested, status: %w[queued processing]).or(
      where(id: requested, status: "uncertain").where(id: verifying).where.not(id: timed_out)
    )
  }

  after_commit :broadcast_issue_progress

  validates :currency, inclusion: { in: %w[MXN] }
  validates :subtotal, :tax_amount, :total, numericality: { greater_than_or_equal_to: 0 }
  validates :uuid, uniqueness: true, allow_nil: true
  validates :uuid, format: { with: UUID_FORMAT }, allow_nil: true
  validates :uuid, presence: true, if: :status_issued?
  validate :total_matches_components

  aasm column: :status, enum: true, whiny_persistence: true do
    state :queued, initial: true
    state :processing
    state :uncertain
    state :rejected
    state :issued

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
    broadcast_status if saved_change_to_status?
  rescue StandardError, LoadError => error
    # Los broadcasts son informativos: un fallo aquí no debe dejar la factura atascada en processing.
    Rails.logger.error("[CfdiInvoice] broadcast de progreso falló: #{error.class}: #{error.message}")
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
end
