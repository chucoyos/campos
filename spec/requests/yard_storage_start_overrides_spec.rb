require "rails_helper"

RSpec.describe "Fecha inicial de resguardo", type: :request do
  let(:container) { create(:container, current_yard_slot: create(:yard_slot)) }

  it "registra la fecha auditada y no permite reemplazarla" do
    admin = create(:user, :admin)
    sign_in admin
    post container_yard_storage_start_override_path(container),
      params: { yard_storage_start_override: { started_on: "2026-01-02", reason: "Registro anterior" } }
    override = container.yard_storage_start_override
    expect(override).to have_attributes(started_on: Date.new(2026, 1, 2), reason: "Registro anterior", created_by: admin)

    post container_yard_storage_start_override_path(container),
      params: { yard_storage_start_override: { started_on: "2026-01-03", reason: "Reemplazo" } }
    expect(flash[:alert]).to be_present
    expect(override.reload).to have_attributes(started_on: Date.new(2026, 1, 2), reason: "Registro anterior")

    get container_path(container)
    expect(response.body).to include("Registro anterior", admin.email)
  end

  it "niega a otros usuarios la captura de la fecha" do
    sign_in create(:user, :cliente, client: container.client)
    post container_yard_storage_start_override_path(container),
      params: { yard_storage_start_override: { started_on: "2026-01-02", reason: "Registro anterior" } }
    expect(response).to redirect_to(root_path)
    expect(container.yard_storage_start_override).to be_nil
  end
end
