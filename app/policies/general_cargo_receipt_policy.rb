class GeneralCargoReceiptPolicy < ApplicationPolicy
  def show?
    user&.admin? || user&.seguridad? ||
      (user&.client_member? && record.cargo_manifest.client_id == user.client_id)
  end

  def issue? = user&.admin? || (user&.client_member? && record.cargo_manifest.client_id == user.client_id)
  def cancel? = issue?
  def gate? = user&.admin? || user&.seguridad?
  def report? = user&.admin? || user&.montacargas?
  def adjust? = user&.admin?
  def confirm? = user&.admin?
end
