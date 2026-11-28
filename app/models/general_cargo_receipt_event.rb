class GeneralCargoReceiptEvent < ApplicationRecord
  belongs_to :general_cargo_receipt
  belongs_to :general_cargo_receipt_pass, optional: true
  belongs_to :user

  validates :event, presence: true
  before_update { throw :abort }
  before_destroy { throw :abort }
end
