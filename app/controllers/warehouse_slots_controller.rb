class WarehouseSlotsController < ApplicationController
  before_action :set_slot

  def show
    authorize @slot
    load_slot_data
  end

  def store
    authorize @slot
    item = movable_items_scope.find(params[:cargo_item_id])
    authorize item, :store?

    item.store_at!(@slot, params[:section], current_user)
    redirect_to warehouse_slot_path(@slot), notice: t("flash.warehouse.stored", code: @slot.code)
  rescue AASM::InvalidTransition, ActiveRecord::RecordInvalid => e
    load_slot_data
    flash.now[:alert] = e.respond_to?(:record) ? e.record.errors.full_messages.to_sentence : t("flash.warehouse.invalid_transition")
    render :show, status: :unprocessable_content
  end

  def movable_items
    authorize @slot, :store?
    term = params[:q].to_s.strip
    return head :bad_request if term.length > 100 || !%w[container other].include?(params[:kind])
    return render json: [] if term.length < 2

    pattern = like(term)
    items = movable_scope(params[:kind]).joins(:cargo_packaging, cargo_manifest: :client).left_joins(cargo_manifest: :container)
      .where("containers.number ILIKE :q OR clients.name ILIKE :q OR cargo_items.description ILIKE :q OR " \
             "cargo_items.origin_identifier ILIKE :q OR cargo_packagings.name ILIKE :q OR " \
             "CAST(cargo_items.id AS text) = :item_id", q: pattern, item_id: term.delete_prefix("#"))
      .includes(:cargo_packaging, :warehouse_slot, cargo_manifest: %i[client container])
      .order("containers.number", "cargo_items.id").limit(20)
    render json: items.map { |item| { label: item_label(item), value: item.id.to_s } }
  end

  private

  def set_slot
    @slot = WarehouseSlot.find_by!(qr_token: params[:id])
  end

  def load_slot_data
    items = @slot.cargo_items.physically_stored.includes(:cargo_packaging, cargo_manifest: :container).to_a
    receipt_manifest_ids = items.filter_map { |item| item.cargo_manifest.id if item.cargo_manifest.requires_general_receipt? }.uniq
    confirmed_ids = GeneralCargoReceipt.where(cargo_manifest_id: receipt_manifest_ids, status: %w[confirmed completed]).pluck(:cargo_manifest_id)
    @pending_receipt_manifest_ids = receipt_manifest_ids - confirmed_ids
    @items_by_section = items.group_by(&:slot_section)
    return unless policy(@slot).store?

    @container_items_available = movable_scope("container").exists?
    @other_items_available = movable_scope("other").exists?
    @selected_item = movable_items_scope.includes(:cargo_packaging, :warehouse_slot, cargo_manifest: %i[client container])
      .find_by(id: params[:cargo_item_id]) if params[:cargo_item_id].present?
  end

  def movable_items_scope
    CargoItem.joins(:cargo_manifest).where(status: %w[captured stored], cargo_manifests: { status: "confirmed" })
             .where("cargo_items.warehouse_slot_id IS DISTINCT FROM ?", @slot.id)
  end

  def movable_scope(kind)
    if kind == "container"
      movable_items_scope.where(status: "captured").where.not(cargo_manifests: { container_id: nil })
    else
      movable_items_scope.where("cargo_items.status = ? OR cargo_manifests.container_id IS NULL", "stored")
    end
  end

  def item_label(item)
    origin = item.cargo_manifest.container&.number || t("cargo_manifests.show.general_cargo")
    [ origin, item.cargo_manifest.client.name, "#{item.description} (#{item.cargo_packaging.name})",
      item.identifier_label, (t("imo.badge") if item.imo?), item.location_label ].compact.join(" · ")
  end
  helper_method :item_label
end
