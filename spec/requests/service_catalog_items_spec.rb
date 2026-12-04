require "rails_helper"

RSpec.describe "Catálogo de servicios", type: :request do
  it "muestra el código sin paréntesis y enlaza al detalle" do
    sign_in create(:user, :admin)
    item = ServiceCatalogItem.find_by!(kind: "storage")

    get service_catalog_items_path

    page = Nokogiri::HTML(response.body)
    expect(page.at_css("a[href='#{service_catalog_item_path(item)}']").text).to eq(item.name)
    expect(response.body).to include(item.code)
    expect(response.body).not_to include("(#{item.code})")
    expect(response.body).to include(edit_service_catalog_item_path(item))
  end

  it "muestra los datos comerciales, SAT y días de gracia en el detalle" do
    sign_in create(:user, :admin)
    item = ServiceCatalogItem.find_by!(kind: "storage")

    get service_catalog_item_path(item)

    expect(response).to have_http_status(:ok)
    expect(response.body).to include(item.name, item.code, "81141601", "Logística", "E48", "Unidad de servicio", "02", item.grace_days.to_s)
    expect(response.body).to include(edit_service_catalog_item_path(item))
  end

  it "no muestra días de gracia para servicios que no son de almacenaje" do
    sign_in create(:user, :admin)
    get service_catalog_item_path(ServiceCatalogItem.find_by!(kind: "truck_to_yard"))
    expect(response.body).not_to include(I18n.t("service_catalog_items.fields.grace_days"))
  end

  it "restringe el detalle del catálogo a administración" do
    sign_in create(:user, :cliente, client: create(:client))
    get service_catalog_item_path(ServiceCatalogItem.find_by!(kind: "storage"))
    expect(response).to redirect_to(root_path)
  end

  it "preselecciona las claves SAT y permite elegir el objeto de impuestos" do
    sign_in create(:user, :admin)
    get new_service_catalog_item_path
    page = Nokogiri::HTML(response.body)
    expect(page.at_css('select[name="service_catalog_item[sat_product_code]"] option[selected]')["value"]).to eq("81141601")
    expect(page.at_css('select[name="service_catalog_item[sat_unit_code]"] option[selected]')["value"]).to eq("E48")
    expect(page.at_css('select[name="service_catalog_item[tax_object]"] option[selected]')["value"]).to eq("02")
    expect(page.css('select[name="service_catalog_item[tax_object]"] option').map { |option| option["value"] }).to eq(%w[02 01])
  end

  it "conserva objeto 01 al editar un servicio existente" do
    sign_in create(:user, :admin)
    item = ServiceCatalogItem.find_by!(kind: "truck_to_yard")
    item.update!(tax_object: "01")
    get edit_service_catalog_item_path(item)
    page = Nokogiri::HTML(response.body)
    expect(page.at_css('select[name="service_catalog_item[tax_object]"] option[selected]')["value"]).to eq("01")
  end

  it "organiza los campos en cuadrículas adaptables y conserva la edición de almacenaje" do
    sign_in create(:user, :admin)
    item = ServiceCatalogItem.find_by!(kind: "storage")
    get edit_service_catalog_item_path(item)
    page = Nokogiri::HTML(response.body)
    grids = page.css("form .grid.sm\\:grid-cols-2")

    expect(grids.size).to eq(2)
    expect(grids.first.at_css('input[name="service_catalog_item[grace_days]"]')["value"]).to eq(item.grace_days.to_s)
    expect(grids.last.at_css('select[name="service_catalog_item[tax_object]"]')).to be_present
    back_link = page.css("a").find { |link| link.text.include?(I18n.t("shared.actions.back")) }
    expect(back_link["href"]).to eq(service_catalog_items_path)
    expect(back_link["class"]).not_to include("hover:underline")
  end

  it "rechaza claves SAT no permitidas" do
    sign_in create(:user, :admin)
    post service_catalog_items_path, params: { service_catalog_item: {
      code: "prueba", name: "Prueba", amount: "100", currency: "MXN", active: true,
      sat_product_code: "99999999", sat_unit_code: "E48", tax_object: "02"
    } }
    expect(response).to have_http_status(:unprocessable_content)
    expect(ServiceCatalogItem.exists?(code: "prueba")).to be(false)
  end

  it "permite guardar objeto de impuestos 01 y conserva los valores SAT seleccionados" do
    sign_in create(:user, :admin)
    post service_catalog_items_path, params: { service_catalog_item: {
      code: "prueba", name: "Prueba", amount: "100", currency: "MXN", active: true,
      sat_product_code: "81141601", sat_unit_code: "E48", tax_object: "01"
    } }
    expect(response).to redirect_to(service_catalog_items_path)
    expect(ServiceCatalogItem.find_by!(code: "prueba")).to have_attributes(
      sat_product_code: "81141601", sat_unit_code: "E48", tax_object: "01"
    )
  end

  it "no permite a clientes administrar el catálogo" do
    sign_in create(:user, :cliente, client: create(:client))
    get service_catalog_items_path
    expect(response).to redirect_to(root_path)
  end
end
