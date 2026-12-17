class CatalogTransferPolicy < ApplicationPolicy
  def export? = user&.admin?
  def import? = user&.admin?
end
