class YardStorageStartOverridesController < ApplicationController
  def create
    @container = Container.find(params[:container_id])
    @override = YardStorageStartOverride.new(override_params.merge(container: @container, created_by: current_user))
    authorize @override
    @container.with_lock { @override.save! }
    redirect_to @container, notice: t("flash.yard_storage_start_overrides.saved")
  rescue ActiveRecord::RecordInvalid => error
    redirect_to @container, alert: error.record.errors.full_messages.to_sentence
  end

  private

  def override_params
    params.expect(yard_storage_start_override: %i[started_on reason])
  end
end
