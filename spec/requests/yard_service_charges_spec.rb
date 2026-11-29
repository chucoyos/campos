require "rails_helper"

RSpec.describe "Servicios de resguardo", type: :request do
  it "muestra a cada cliente solamente sus propios servicios" do
    own = create(:container)
    other = create(:container)
    [ own, other ].each do |container|
      pass = create(:movement_pass, :standalone, container: container, movement_type: "traspaleo")
      order = create(:work_order, container: container, movement_pass: pass, movement_type: "traspaleo", to_yard_slot: nil)
      CraneTaskService.complete(work_order: order, user: create(:user, :grua))
    end
    sign_in create(:user, :cliente, client: own.client)
    get yard_service_charges_path
    expect(response.body).to include(own.number)
    expect(response.body).not_to include(other.number)
  end

  it "no permite a Grúa consultar importes" do
    sign_in create(:user, :grua)
    get yard_service_charges_path
    expect(response).to redirect_to(root_path)
  end
end
