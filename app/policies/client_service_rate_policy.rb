class ClientServiceRatePolicy < ApplicationPolicy
  def create? = user&.admin?
  def update? = user&.admin?
  def destroy? = user&.admin?
end
