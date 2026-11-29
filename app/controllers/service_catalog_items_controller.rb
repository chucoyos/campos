class ServiceCatalogItemsController < ApplicationController
  before_action :set_item, only: %i[show edit update]

  def index
    authorize ServiceCatalogItem
    @pagy, @items = paginate(policy_scope(ServiceCatalogItem).order(:name))
  end

  def show
  end

  def new
    @item = ServiceCatalogItem.new(currency: "MXN", active: true, sat_product_code: "81141601",
                                   sat_unit_code: "E48", tax_object: "02")
    authorize @item
  end

  def create
    @item = ServiceCatalogItem.new(item_params)
    authorize @item
    if @item.save
      redirect_to service_catalog_items_path, notice: t("flash.service_catalog_items.saved")
    else
      render :new, status: :unprocessable_entity
    end
  end

  def edit
  end

  def update
    if @item.update(item_params)
      redirect_to service_catalog_items_path, notice: t("flash.service_catalog_items.saved")
    else
      render :edit, status: :unprocessable_entity
    end
  end

  private

  def set_item
    @item = ServiceCatalogItem.find(params[:id])
    authorize @item
  end

  def item_params
    params.expect(service_catalog_item: %i[code name amount currency active sat_product_code sat_unit_code tax_object grace_days])
  end
end
