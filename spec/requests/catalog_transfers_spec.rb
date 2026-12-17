require "rails_helper"

RSpec.describe "Catalog transfers", type: :request do
  it "renders the export and import controls for each catalog" do
    sign_in create(:user, :admin)
    {
      "clients" => clients_path,
      "carriers" => carriers_path,
      "service_catalog_items" => service_catalog_items_path,
      "cargo_packagings" => cargo_packagings_path
    }.each do |catalog, path|
      get path
      expect(response).to have_http_status(:ok)
      document = Nokogiri::HTML(response.body)
      section = document.at_css('details[aria-labelledby="catalog-transfer-title"]')
      expect(section).to be_present
      expect(section["open"]).to be_nil
      expect(section.at_css("summary").text).to include(I18n.t("catalog_transfer.title"))
      expect(section.at_css(%(a[href="#{export_catalog_transfer_path(catalog: catalog)}"]))).to be_present
      form = section.at_css(%(form[action="#{import_catalog_transfer_path(catalog: catalog)}"][method="post"]))
      expect(form.at_css('input[type="file"][name="file"][accept=".xlsx"][required]')).to be_present
      expect(form.at_css('button[type="submit"]')).to be_present
    end
  end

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
