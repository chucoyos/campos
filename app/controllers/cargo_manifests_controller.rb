class CargoManifestsController < ApplicationController
  include CargoManifestData

  before_action :set_cargo_manifest, only: %i[show edit update destroy template import confirm reopen start_initial_inventory]

  def index
    authorize CargoManifest
    scope = policy_scope(CargoManifest).with_items_count
      .left_joins(:client, container: :master_bl).includes(:client, container: :master_bl)
    valid_dates = valid_filter_dates?
    valid_client = valid_filter_client?
    scope = valid_dates && valid_client ? apply_filters(scope) : scope.none
    @pagy, @cargo_manifests = paginate(scope.order(cargo_manifests: { created_at: :desc }))
  end

  def show
    load_show_data
    @events = @cargo_manifest.events.includes(:user).order(created_at: :desc, id: :desc) if policy(@cargo_manifest).history?
  end

  def new
    @cargo_manifest = CargoManifest.new
    @cargo_manifest.client = current_user.client if current_user.client_member?
    authorize @cargo_manifest
    load_form_options
  end

  def create
    @cargo_manifest = CargoManifest.new(cargo_manifest_params)
    @cargo_manifest.client_id = current_user.client_id if current_user.client_member?
    authorize @cargo_manifest

    if @cargo_manifest.save
      redirect_to(params[:return_to] == "container" && @cargo_manifest.container ? @cargo_manifest.container : @cargo_manifest,
        notice: t("flash.cargo_manifests.create"))
    else
      load_form_options
      render :new, status: :unprocessable_content
    end
  end

  def edit
    authorize @cargo_manifest, :update?
    load_form_options
  end

  def update
    authorize @cargo_manifest, :update?
    updated = @cargo_manifest.with_lock do
      authorize @cargo_manifest, :update?
      @cargo_manifest.update(cargo_manifest_params)
    end
    if updated
      redirect_to @cargo_manifest, notice: t("flash.cargo_manifests.update")
    else
      load_form_options
      render :edit, status: :unprocessable_content
    end
  end

  def destroy
    authorize @cargo_manifest, :destroy?
    destroyed = @cargo_manifest.with_lock do
      authorize @cargo_manifest, :destroy?
      @cargo_manifest.destroy
    end
    if destroyed
      redirect_to cargo_manifests_path, notice: t("flash.cargo_manifests.destroy")
    else
      redirect_to @cargo_manifest, alert: @cargo_manifest.errors.full_messages.to_sentence
    end
  end

  def confirm
    authorize @cargo_manifest, :confirm?
    @cargo_manifest.with_lock do
      authorize @cargo_manifest, :confirm?
      if @cargo_manifest.initial_inventory?
        InitialCargoCapture.new(manifest: @cargo_manifest, user: current_user).complete!
      else
        @cargo_manifest.confirm_by!(current_user)
      end
    end
    redirect_back_or_to @cargo_manifest, notice: t("flash.cargo_manifests.confirm")
  rescue AASM::InvalidTransition
    @cargo_manifest.errors.add(:base, :cannot_confirm)
    load_show_data
    render :show, status: :unprocessable_content
  rescue ActiveRecord::RecordInvalid => error
    redirect_to @cargo_manifest, alert: error.record.errors.full_messages.to_sentence
  end

  def start_initial_inventory
    authorize @cargo_manifest, :start_initial_inventory?
    InitialCargoCapture.new(manifest: @cargo_manifest, user: current_user).start!
    redirect_to @cargo_manifest, notice: t("initial_inventory.cargo_started")
  rescue ActiveRecord::RecordInvalid => error
    redirect_to @cargo_manifest, alert: error.record.errors.full_messages.to_sentence
  end

  def reopen
    authorize @cargo_manifest, :reopen?
    @cargo_manifest.reopen_by!(current_user)
    redirect_back_or_to @cargo_manifest, notice: t("flash.cargo_manifests.reopen")
  rescue AASM::InvalidTransition
    redirect_to @cargo_manifest, alert: t("flash.cargo_manifests.invalid_transition")
  end

  def template
    send_data CargoItemSpreadsheet.template, filename: "mercancias_#{template_label}.xlsx",
      type: CargoItemSpreadsheet::CONTENT_TYPE, disposition: "attachment"
  end

  def import
    authorize @cargo_manifest, :import?
    result = @cargo_manifest.with_lock do
      authorize @cargo_manifest, :import?
      CargoItemImporter.new(@cargo_manifest, params[:file]).call
    end
    if result.success?
      redirect_back_or_to @cargo_manifest, notice: t("flash.cargo_manifests.import", count: result.created)
    else
      @import_errors = result.errors
      load_show_data
      render :show, status: :unprocessable_content
    end
  end

  private

  def filter_fields
    today = @filter_today ||= Date.current
    [
      { name: "container", type: :text, label: t("cargo_manifests.index.filter_container"),
        apply: ->(scope, value) { scope.where("containers.number ILIKE ?", like(value)) } },
      { name: "client_id", type: :autocomplete, label: t("cargo_manifests.index.filter_client"),
        options: filter_clients, apply: ->(scope, value) { scope.where(cargo_manifests: { client_id: value }) } },
      { name: "mbl", type: :text, label: t("filters.master_bl"),
        apply: ->(scope, value) { scope.where("master_bls.number ILIKE ?", like(value)) } },
      { name: "status", type: :select, label: t("cargo_manifests.index.filter_status"),
        options: %w[draft confirmed].map { |value| [ t("cargo_manifests.statuses.#{value}"), value ] },
        apply: ->(scope, value) { scope.where(cargo_manifests: { status: value }) } },
      { name: "from_date", type: :date, label: t("cargo_manifests.index.filter_from"),
        default: today.prev_month(3).iso8601, show_default: true, allow_blank: true,
        apply: ->(scope, value) { scope.where("cargo_manifests.created_at >= ?", Date.iso8601(value).in_time_zone.beginning_of_day) } },
      { name: "to_date", type: :date, label: t("cargo_manifests.index.filter_to"),
        default: today.iso8601, show_default: true, allow_blank: true,
        apply: ->(scope, value) { scope.where("cargo_manifests.created_at < ?", (Date.iso8601(value) + 1).in_time_zone.beginning_of_day) } },
      { name: "origin", type: :select, label: t("cargo_manifests.index.filter_origin"),
        options: [ [ t("cargo_manifests.index.container_cargo"), "container" ], [ t("cargo_manifests.index.general_cargo"), "general" ] ],
        apply: ->(scope, value) { value == "container" ? scope.where.not(cargo_manifests: { container_id: nil }) : scope.where(cargo_manifests: { container_id: nil }) } },
      { name: "imo", type: :select, label: t("cargo_manifests.index.filter_imo"),
        options: [ [ t("cargo_manifests.index.imo_yes"), "yes" ], [ t("cargo_manifests.index.imo_no"), "no" ] ],
        apply: ->(scope, value) {
          imo = value == "yes"
          scope.where("(cargo_manifests.container_id IS NOT NULL AND containers.imo = ?) OR " \
            "(cargo_manifests.container_id IS NULL AND cargo_manifests.general_imo = ?)", imo, imo)
        } }
    ]
  end

  def valid_filter_dates?
    dates = filter_fields.select { |field| field[:type] == :date }.map do |field|
      value = filter_value(field)
      next if value.blank?

      raise Date::Error unless value.match?(/\A\d{4}-\d{2}-\d{2}\z/)
      Date.iso8601(value)
    end
    raise Date::Error if dates.all? && dates.first > dates.last

    true
  rescue Date::Error
    @filter_date_error = true
    flash.now[:alert] = t("cargo_manifests.index.invalid_date")
    false
  end

  def filter_clients
    @filter_clients ||= Client.where(id: policy_scope(CargoManifest).select(:client_id)).order(:name, :id).pluck(:name, :id)
  end

  def valid_filter_client?
    value = params[:client_id].to_s.strip
    return true if value.blank? || filter_clients.any? { |_name, id| id.to_s == value }

    @filter_client_error = true
    flash.now[:alert] = t("cargo_manifests.index.invalid_client")
    false
  end

  def set_cargo_manifest
    @cargo_manifest = policy_scope(CargoManifest).find(params[:id])
    authorize @cargo_manifest
  end

  def template_label
    @cargo_manifest.container&.number&.parameterize(preserve_case: true) || "carga_general_#{@cargo_manifest.id}"
  end

  def load_show_data
    load_cargo_manifest_data(@cargo_manifest)
  end

  def load_form_options
    @clients = Client.order(:name) if current_user.admin? || current_user.seguridad?
    taken = CargoManifest.where.not(container_id: nil).where.not(id: @cargo_manifest.id).select(:container_id)
    @containers = policy_scope(Container).joins(:master_bl).includes(:master_bl).where.not(id: taken).order(:number)
  end

  def cargo_manifest_params
    permitted = %i[container_id general_imo]
    permitted << :client_id if current_user.admin? || current_user.seguridad?
    params.expect(cargo_manifest: permitted)
  end
end
