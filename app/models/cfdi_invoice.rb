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

  def verified_confirmation? = provider_confirmation_verified == true && uuid.present? && UUID_FORMAT.match?(uuid)

  def total_matches_components
    return if subtotal.nil? || tax_amount.nil? || total.nil?
    errors.add(:total, :invalid) unless total == subtotal + tax_amount
  end
end
