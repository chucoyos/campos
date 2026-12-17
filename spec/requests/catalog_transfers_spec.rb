require "rails_helper"

RSpec.describe "Catalog transfers", type: :request do
  it "allows administrators to export a catalog" do
    sign_in create(:user, :admin)
    get export_catalog_transfer_path(catalog: "clients")

    expect(response).to have_http_status(:ok)
    expect(response.media_type).to eq(CatalogSpreadsheet::CONTENT_TYPE)
  end

  it "does not allow clients to export or import catalogs" do
    sign_in create(:user, :cliente)
    get export_catalog_transfer_path(catalog: "clients")
    expect(response).not_to have_http_status(:ok)
    post import_catalog_transfer_path(catalog: "clients")
    expect(response).not_to have_http_status(:ok)
  end
end
