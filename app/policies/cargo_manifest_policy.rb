class CargoManifestPolicy < ApplicationPolicy
  def index? = manager? || client_user?
  def show? = manager? || owner?
  def create? = manager? || (owner? && client_may_manage?)
  def update? = record.draft? && (!record.initial_inventory? || user&.admin?) && (manager? || (owner? && client_may_manage?))
  def destroy? = record.draft? && (!record.initial_inventory? || user&.admin?) && (user&.admin? || (owner? && client_may_manage?))
  def confirm? = record.draft? && (!record.initial_inventory? || user&.admin?) && (manager? || (owner? && client_may_manage?))
  def reopen? = record.confirmed? && user&.admin? && !record.general_cargo_receipt && !record.initial_inventory?
  def history? = user&.admin?
  def template? = show?
  def import? = update? && !record.initial_inventory?
  def start_initial_inventory? = record.draft? && !record.initial_inventory? && user&.admin?
  def stage_photos? = record.is_a?(CargoManifest) && record.general_cargo? && show?
  def manage_stage_photos? = record.is_a?(CargoManifest) && record.general_cargo? && user&.admin?

  class Scope < Scope
    def resolve
      if user&.admin? || user&.seguridad?
        scope.all
      elsif user&.client_member?
        scope.for_client(user.client_id)
      else
        scope.none
      end
    end
  end

  private

  def manager? = user&.admin? || user&.seguridad?
  def client_user? = user&.client_member?
  def owner? = client_user? && record.is_a?(CargoManifest) && record.client_id == user.client_id

  def client_may_manage?
    record.container.nil? || record.container.master_bl&.open_for_client?
  end
end
