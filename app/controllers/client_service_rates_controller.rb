class ClientServiceRatesController < ApplicationController
  def update
    @client = Client.find(params[:client_id])
    @service = ServiceCatalogItem.find(params[:service_catalog_item_id])
    @client.with_lock do
      @rate = @client.client_service_rates.find_or_initialize_by(service_catalog_item: @service)
      authorize @rate, @rate.new_record? ? :create? : :update?
      attributes = rate_params
      @rate.assign_attributes(attributes)
      if attributes.values.all?(&:blank?)
        @rate.destroy! if @rate.persisted?
      else
        @rate.save!
      end
    end
    redirect_to @client, notice: t("flash.client_service_rates.saved")
  rescue ActiveRecord::RecordInvalid => error
    redirect_to @client, alert: error.record.errors.full_messages.to_sentence
  end

  private

  def rate_params
    params.expect(client_service_rate: %i[amount grace_days])
  end
end
