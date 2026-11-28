class WarehouseSlotsController < ApplicationController
  before_action :set_slot

  def show
    authorize @slot
    load_slot_data
  end

  def store
    authorize @slot
    item = movable_items.find(params[:cargo_item_id])
    authorize item, :store?

    item.store_at!(@slot, params[:section], current_user)
    redirect_to warehouse_slot_path(@slot), notice: t("flash.warehouse.stored", code: @slot.code)
  rescue AASM::InvalidTransition, ActiveRecord::RecordInvalid => e
    load_slot_data
    flash.now[:alert] = e.respond_to?(:record) ? e.record.errors.full_messages.to_sentence : t("flash.warehouse.invalid_transition")
    render :show, status: :unprocessable_content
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
    @movable_items = movable_items.includes(:cargo_packaging, cargo_manifest: %i[client container]).order(:status, :id).limit(200).to_a
    ActiveRecord::Associations::Preloader.new(records: @movable_items.select(&:warehouse_slot_id?), associations: :warehouse_slot).call
  end

  # Líneas de capturas confirmadas que aún no están en esta ubicación (incluye reubicaciones).
  def movable_items
    CargoItem.joins(:cargo_manifest).where(status: %w[captured stored], cargo_manifests: { status: "confirmed" })
             .where("cargo_items.warehouse_slot_id IS DISTINCT FROM ?", @slot.id)
  end
end
