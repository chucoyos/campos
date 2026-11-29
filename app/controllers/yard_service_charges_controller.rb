class YardServiceChargesController < ApplicationController
  def index
    authorize YardServiceCharge
    scope = policy_scope(YardServiceCharge).includes(:client, :container).order(created_at: :desc, id: :desc)
    @pagy, @charges = paginate(scope)
  end
end
