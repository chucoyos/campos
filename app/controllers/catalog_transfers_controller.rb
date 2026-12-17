class CatalogTransfersController < ApplicationController
  before_action :set_catalog

  def export
    authorize :catalog_transfer
    config = CatalogSpreadsheet::CATALOGS.fetch(@catalog)
    records = policy_scope(config.fetch(:model)).order(:id)
    send_data CatalogSpreadsheet.export(@catalog, records), filename: "#{@catalog}.xlsx",
      type: CatalogSpreadsheet::CONTENT_TYPE, disposition: "attachment"
  end

  def import
    authorize :catalog_transfer
    result = CatalogImporter.new(@catalog, params[:file]).call
    if result.errors.any?
      redirect_to catalog_path, alert: result.errors.to_sentence
    else
      redirect_to catalog_path, notice: t("catalog_transfer.imported",
        created: result.created, skipped: result.skipped.size, rows: result.skipped.join(", ").presence || "—")
    end
  end

  private

  def set_catalog
    @catalog = params[:catalog]
    raise ActiveRecord::RecordNotFound unless CatalogSpreadsheet::CATALOGS.key?(@catalog)
  end

  def catalog_path
    case @catalog
    when "clients" then clients_path
    when "carriers" then carriers_path
    when "service_catalog_items" then service_catalog_items_path
    when "cargo_packagings" then cargo_packagings_path
    end
  end
end
