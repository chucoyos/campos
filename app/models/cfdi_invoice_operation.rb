class CfdiInvoiceOperation < ApplicationRecord
  include AASM

  belongs_to :cfdi_invoice, inverse_of: :operations
  has_many :events, class_name: "CfdiInvoiceEvent", inverse_of: :cfdi_invoice_operation, dependent: :restrict_with_error

  enum :kind, { issue: "issue", email: "email", sync_documents: "sync_documents", cancel: "cancel" }, prefix: true
  enum :status, { pending: "pending", processing: "processing", succeeded: "succeeded",
                  failed: "failed", uncertain: "uncertain" }, prefix: true

  validates :kind, :operation_key, presence: true
  validates :operation_key, uniqueness: true
  validates :attempt, numericality: { only_integer: true, greater_than: 0 },
                      uniqueness: { scope: [ :cfdi_invoice_id, :kind ] }

  aasm column: :status, enum: true, whiny_persistence: true do
    state :pending, initial: true
    state :processing
    state :succeeded
    state :failed
    state :uncertain

    event :claim do
      transitions from: :pending, to: :processing
    end

    event :succeed do
      transitions from: :processing, to: :succeeded
    end

    event :fail do
      transitions from: :processing, to: :failed
    end

    event :fail_preflight do
      transitions from: :pending, to: :failed
    end

    event :mark_uncertain do
      transitions from: :processing, to: :uncertain
    end

    event :fail_uncertain do
      transitions from: :uncertain, to: :failed
    end

    event :confirm_uncertain do
      transitions from: :uncertain, to: :succeeded
    end
  end
end
