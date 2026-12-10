class CfdiInvoicePolicy < ApplicationPolicy
  def index? = user&.admin? || (user&.cliente? && user.client_id.present?)
  def show? = user&.admin? || (user&.cliente? && user.client_id.present? && record.client_id == user.client_id)
  def create? = user&.admin?
  def update? = user&.admin? && record.status_queued? && !record.events.exists?(kind: "issue_requested")
  def request_issue? = user&.admin? && record.status_queued?
  def retry_issue? = user&.admin? && record.status_rejected?
  def destroy? = user&.admin? && record.status_queued? && record.uuid.blank? && record.provider_id.blank? && !record.events.exists?(kind: "issue_requested")
  def retry_email? = user&.admin? && record.emailable?
  def resend_email? = user&.admin? && record.emailable? && record.uuid.present?

  def request_cancel? = user&.admin? && record.status_issued? && record.uuid.present?
  def reconcile_cancel? = user&.admin? && record.status_cancel_pending?

  def sync_documents? = user&.admin? && record.emailable? && record.uuid.present?
  def download? = show?

  class Scope < Scope
    def resolve
      return scope.all if user&.admin?
      return scope.where(client_id: user.client_id) if user&.cliente? && user.client_id.present?

      scope.none
    end
  end
end
