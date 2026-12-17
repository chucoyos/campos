class InitialInventoryPolicy < ApplicationPolicy
  def create? = user&.admin?
end
