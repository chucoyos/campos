class YardStorageStartOverridePolicy < ApplicationPolicy
  def create? = user&.admin?
end
