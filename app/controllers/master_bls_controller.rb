class MasterBlsController < ApplicationController
  include ActiveStorage::SetCurrent

  before_action :set_master_bl, only: %i[show edit update destroy confirm_destroy template import confirm_cargo upload_document document remove_document]

  def index
    authorize MasterBl
    scope = apply_filters(policy_scope(MasterBl).with_dispatch_inventory.includes(:client))
    scope = if params[:sort] == "available"
      scope.order(Arel.sql("COALESCE(dispatch_inventory.available_units, 0) ASC"), MasterBl.registration_date_expression.asc, :created_at, :id)
    else
      scope.order(MasterBl.registration_date_expression.asc, :created_at, :id)
    end
    @pagy, @master_bls = paginate(scope)
  end

  def show
    load_containers
  end

  def new
    @master_bl = MasterBl.new
    authorize @master_bl
  end

  def create
    @master_bl = MasterBl.new(master_bl_params)
    @master_bl.client_id = current_user.client_id if current_user.client_member?
    authorize @master_bl

    if save_master_bl
      redirect_to @master_bl, notice: t("flash.master_bls.create")
    else
      render :new, status: :unprocessable_content
    end
  end

  def edit
  end

  def update
    if save_master_bl(master_bl_params)
      redirect_to master_bls_path, notice: t("flash.master_bls.update")
    else
      render :edit, status: :unprocessable_content
    end
  end

  def confirm_destroy
    @deletion_review = MasterBlDeletion.new(master_bl: @master_bl, user: current_user).preview
  end

  def destroy
    result = MasterBlDeletion.new(master_bl: @master_bl, user: current_user).call(token: params[:confirmation_token])
    if result.errors.empty?
      redirect_to master_bls_path, notice: t("flash.master_bls.destroy")
    else
      redirect_to confirm_destroy_master_bl_path(@master_bl), alert: result.errors.join(" ")
    end
  end

  def template
    send_data ContainerSpreadsheet.template(master_bl: @master_bl), filename: "#{@master_bl.number.parameterize(preserve_case: true)}.xlsx", type: ContainerSpreadsheet::CONTENT_TYPE, disposition: "attachment"
  end

  def import
    result = ContainerImporter.new(@master_bl, params[:file], user: current_user).call

    if result.success?
      redirect_to @master_bl, notice: t("flash.master_bls.import_combined", containers: result.created, cargo: result.cargo_created)
    else
      @import_errors = result.errors
      load_containers
      render :show, status: :unprocessable_content
    end
  end

  def confirm_cargo
    authorize @master_bl, :confirm_cargo?
    result = MasterBlCargoConfirmation.new(master_bl: @master_bl, user: current_user).call(token: params[:confirmation_token])
    if result.errors.any?
      redirect_to @master_bl, alert: result.errors.join(" ")
    else
      notice = result.confirmed.positive? ? t("master_bls.bulk_confirmation.success", count: result.confirmed) : t("master_bls.bulk_confirmation.none")
      notice += " #{t('master_bls.bulk_confirmation.excluded', numbers: result.excluded.join(', '))}" if result.excluded.any?
      redirect_to @master_bl, notice: notice
    end
  end

  def upload_document
    file = params[:document]

    if file.blank?
      redirect_to @master_bl, alert: t("flash.master_bls.document_missing")
    elsif @master_bl.update(document: file)
      redirect_to @master_bl, notice: t("flash.master_bls.document_uploaded")
    else
      @document_errors = @master_bl.errors.full_messages_for(:document)
      @master_bl.reload
      load_containers
      render :show, status: :unprocessable_content
    end
  end

  def document
    return redirect_to @master_bl, alert: t("flash.master_bls.document_not_found") unless @master_bl.document.attached?

    redirect_to @master_bl.document.url(expires_in: 5.minutes, disposition: :inline), allow_other_host: true
  end

  def remove_document
    @master_bl.document.purge_later
    redirect_to @master_bl, notice: t("flash.master_bls.document_removed")
  end

  private

  def filter_fields
    fields = [
      { name: "q", type: :text, label: t("filters.number"),
        apply: ->(scope, value) { scope.where("master_bls.number ILIKE ?", like(value)) } },
      { name: "availability", type: :select, label: t("master_bls.inventory.availability"),
        options: %w[available unavailable uncaptured].map { |value| [ t("master_bls.inventory.#{value}"), value ] },
        apply: ->(scope, value) {
          case value
          when "available" then scope.where("COALESCE(dispatch_inventory.available_units, 0) > 0")
          when "unavailable" then scope.where("COALESCE(dispatch_inventory.captured_units, 0) > 0 AND COALESCE(dispatch_inventory.available_units, 0) = 0")
          when "uncaptured" then scope.where("COALESCE(dispatch_inventory.captured_units, 0) = 0")
          end
        } },
      { name: "sort", type: :select, label: t("master_bls.inventory.order"),
        options: [ [ t("master_bls.inventory.oldest"), "oldest" ], [ t("master_bls.inventory.least_available"), "available" ] ],
        apply: ->(scope, _) { scope } },
      { name: "from_date", type: :date, label: t("master_bls.inventory.from_date"),
        apply: ->(scope, value) { date_filter(scope, value, :from) } },
      { name: "to_date", type: :date, label: t("master_bls.inventory.to_date"),
        apply: ->(scope, value) { date_filter(scope, value, :to) } }
    ]
    return fields unless current_user.admin?

    fields << { name: "client_id", type: :select, label: MasterBl.human_attribute_name(:client),
                options: Client.order(:name).pluck(:name, :id),
                apply: ->(scope, value) { scope.where(client_id: value) } }
  end

  def date_filter(scope, value, direction)
    date = Date.iso8601(value)
    registration_date = MasterBl.registration_date_expression
    scope.where(direction == :from ? registration_date.gteq(date) : registration_date.lteq(date))
  rescue Date::Error
    flash.now[:alert] = t("master_bls.inventory.invalid_date")
    scope.none
  end

  def load_containers
    @containers = @master_bl.containers.order(:number)
    @bulk_confirmation = MasterBlCargoConfirmation.new(master_bl: @master_bl, user: current_user).preview if policy(@master_bl).confirm_cargo?
  end

  def set_master_bl
    @master_bl = policy_scope(MasterBl).find(params[:id])
    authorize @master_bl
  end

  def master_bl_params
    permitted = %i[number]
    permitted << :client_id if current_user.admin?
    params.expect(master_bl: permitted)
  end

  def save_master_bl(attributes = {})
    if ActiveModel::Type::Boolean.new.cast(params[:initial_inventory])
      authorize :initial_inventory, :create?
      InitialMasterBlCapture.new(master_bl: @master_bl, user: current_user, attributes: attributes,
        source_date: params[:initial_registered_on]).call
    elsif attributes.present?
      @master_bl.update(attributes)
    else
      @master_bl.save
    end
  end
end
