class ClientFiscalProfilePolicy < ApplicationPolicy
  def show? = user&.admin?
  def create? = user&.admin?
  def update? = user&.admin?
end
