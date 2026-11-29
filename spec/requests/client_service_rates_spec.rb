require "rails_helper"

RSpec.describe "Tarifas especiales", type: :request do
  let(:client) { create(:client) }
  let(:storage) { ServiceCatalogItem.find_by!(kind: "storage") }

  it "permite al administrador guardar y eliminar excepciones sin cambiar la tarifa global" do
    sign_in create(:user, :admin)
    get client_path(client)
    expect(response.body).to include(I18n.t("client_service_rates.title"), client_service_rate_path(client, service_catalog_item_id: storage.id))

    patch client_service_rate_path(client, service_catalog_item_id: storage.id),
      params: { client_service_rate: { amount: "75.00", grace_days: "3" } }
    expect(client.client_service_rates.find_by!(service_catalog_item: storage)).to have_attributes(amount: 75, grace_days: 3)
    expect(storage.reload).to have_attributes(amount: 100, grace_days: 7)

    patch client_service_rate_path(client, service_catalog_item_id: storage.id),
      params: { client_service_rate: { amount: "", grace_days: "" } }
    expect(client.client_service_rates).to be_empty
  end

  it "rechaza días de gracia en servicios de maniobra" do
    sign_in create(:user, :admin)
    movement = ServiceCatalogItem.find_by!(kind: "truck_to_yard")
    patch client_service_rate_path(client, service_catalog_item_id: movement.id),
      params: { client_service_rate: { amount: "", grace_days: "2" } }
    expect(client.client_service_rates).to be_empty
    expect(flash[:alert]).to be_present
  end

  it "niega a clientes modificar tarifas" do
    sign_in create(:user, :cliente, client: client)
    patch client_service_rate_path(client, service_catalog_item_id: storage.id),
      params: { client_service_rate: { amount: "1", grace_days: "1" } }
    expect(response).to redirect_to(root_path)
    expect(client.client_service_rates).to be_empty
  end
end
