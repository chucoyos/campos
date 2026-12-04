class CfdiInvoiceEvent < ApplicationRecord
  belongs_to :cfdi_invoice, inverse_of: :events
  belongs_to :cfdi_invoice_operation, inverse_of: :events, optional: true
  belongs_to :actor, class_name: "User", optional: true

  validates :kind, presence: true
  validate :operation_belongs_to_invoice

  before_update :prevent_modification
  before_destroy :prevent_modification

  private

  def operation_belongs_to_invoice
    return unless cfdi_invoice_operation && cfdi_invoice
    errors.add(:cfdi_invoice_operation, :invalid) unless cfdi_invoice_operation.cfdi_invoice == cfdi_invoice
  end

  def prevent_modification
    errors.add(:base, :immutable)
    throw :abort
  end
end
