class YardServiceChargePolicy < ApplicationPolicy
  def index? = user&.admin? || (user&.cliente? && user.client_id.present?)
  def show? = user&.admin? || (user&.cliente? && record.client_id == user.client_id)

  class Scope < Scope
    def resolve
      return scope.all if user&.admin?
      return scope.where(client_id: user.client_id) if user&.cliente? && user.client_id.present?

      scope.none
    end
  end
end
