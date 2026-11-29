class ClientFiscalProfilesController < ApplicationController
  before_action :set_client

  def new
    @profile = @client.client_fiscal_profile || @client.build_client_fiscal_profile(country_code: "MEX")
    authorize @profile, :create?
    redirect_to edit_client_fiscal_profile_path(@client) if @profile.persisted?
  end

  def create
    @profile = ClientFiscalProfile.new(profile_params.merge(client: @client))
    authorize @profile, :create?
    saved = @client.with_lock do
      @profile.save
    end
    if saved
      redirect_to @client, notice: t("flash.client_fiscal_profiles.saved")
    else
      render :new, status: :unprocessable_content
    end
  end

  def edit
    @profile = @client.client_fiscal_profile || raise(ActiveRecord::RecordNotFound)
    authorize @profile, :update?
  end

  def update
    @profile = @client.client_fiscal_profile || raise(ActiveRecord::RecordNotFound)
    authorize @profile, :update?
    if @profile.update(profile_params)
      redirect_to @client, notice: t("flash.client_fiscal_profiles.saved")
    else
      render :edit, status: :unprocessable_content
    end
  end

  private

  def set_client
    @client = policy_scope(Client).find(params[:client_id])
  end

  def profile_params
    params.expect(client_fiscal_profile: %i[rfc legal_name tax_regime_code cfdi_use_code payment_form_code
      payment_method_code country_code state postal_code email street neighborhood exterior_number interior_number municipality])
  end
end
