require "rails_helper"

RSpec.describe "Initial MBL capture", type: :request do
  let(:client) { create(:client) }

  it "records an audited historical date and orders MBLs by it" do
    sign_in create(:user, :admin)
    create(:master_bl, client: client, number: "NEWER")
    post master_bls_path, params: {
      master_bl: { number: "OLDER", client_id: client.id },
      initial_inventory: "1", initial_registered_on: "2020-01-02"
    }

    record = MasterBl.find_by!(number: "OLDER")
    expect(response).to redirect_to(master_bl_path(record))
    expect(record.initial_inventory_snapshot.source_date).to eq(Date.new(2020, 1, 2))
    expect(record.registration_date).to eq(Date.new(2020, 1, 2))
    get master_bls_path
    expect(response.body.index("OLDER")).to be < response.body.index("NEWER")
    expect(response.body).to include(I18n.l(Date.new(2020, 1, 2)))
    get master_bls_path, params: { from_date: "2020-01-02", to_date: "2020-01-02" }
    expect(response.body).to include("OLDER")
    expect(response.body).not_to include("NEWER")
  end

  it "does not allow a client to activate the initial inventory option" do
    user = create(:user, :cliente, client: client)
    sign_in user
    expect {
      post master_bls_path, params: { master_bl: { number: "UNAUTHORIZED" }, initial_inventory: "1" }
    }.not_to change(MasterBl, :count)
  end

  it "rejects a future historical date without creating an MBL" do
    sign_in create(:user, :admin)
    expect {
      post master_bls_path, params: {
        master_bl: { number: "FUTURE", client_id: client.id },
        initial_inventory: "1", initial_registered_on: 1.day.from_now.to_date.iso8601
      }
    }.not_to change(MasterBl, :count)
    expect(response).to have_http_status(:unprocessable_content)
  end

  context "with an initial inventory MBL" do
    let(:admin) { create(:user, :admin) }
    let(:master_bl) { create(:master_bl, client: client, initial_registered_on: Date.new(2020, 1, 2)) }
    let!(:snapshot) { InitialInventorySnapshot.create!(record: master_bl, created_by: admin, source_date: master_bl.initial_registered_on) }

    before { sign_in admin }

    it "deletes an MBL without containers and its initial inventory snapshot" do
      get confirm_destroy_master_bl_path(master_bl)
      token = Nokogiri::HTML(response.body).at_css('input[name="confirmation_token"]')["value"]
      expect { delete master_bl_path(master_bl), params: { confirmation_token: token } }.to change(MasterBl, :count).by(-1)
        .and change(InitialInventorySnapshot, :count).by(-1)
      expect(response).to redirect_to(master_bls_path)
    end

    it "does not delete an MBL or its snapshot when its container has an assignment" do
      container = create(:container, :with_master_bl, master_bl: master_bl)
      create(:container_assignment, container: container)
      token = MasterBlDeletion.new(master_bl: master_bl, user: admin).preview.token
      expect { delete master_bl_path(master_bl), params: { confirmation_token: token } }.not_to change(MasterBl, :count)
      expect(InitialInventorySnapshot.exists?(snapshot.id)).to be(true)
      expect(flash[:alert]).to include("asignaciones")
    end

    it "allows an administrator to correct and clear the historical date" do
      container = create(:container, :with_master_bl, master_bl: master_bl)
      assignment = create(:container_assignment, container: container)
      get edit_master_bl_path(master_bl)
      expect(Nokogiri::HTML(response.body).at_css('input[name="initial_registered_on"]')["value"]).to eq("2020-01-02")

      patch master_bl_path(master_bl), params: {
        master_bl: { number: master_bl.number }, initial_inventory: "1", initial_registered_on: "2021-03-04"
      }
      expect(response).to redirect_to(master_bls_path)
      expect(master_bl.reload.initial_registered_on).to eq(Date.new(2021, 3, 4))
      expect(snapshot.reload.source_date).to eq(Date.new(2021, 3, 4))
      expect(ContainerAssignment.exists?(assignment.id)).to be(true)
      get master_bls_path, params: { from_date: "2021-03-04", to_date: "2021-03-04" }
      expect(response.body).to include(master_bl.number)

      patch master_bl_path(master_bl), params: {
        master_bl: { number: master_bl.number }, initial_inventory: "1", initial_registered_on: ""
      }
      expect(master_bl.reload.initial_registered_on).to be_nil
      expect(snapshot.reload.source_date).to be_nil
    end

    it "preserves both dates when a correction is invalid or omitted" do
      patch master_bl_path(master_bl), params: {
        master_bl: { number: master_bl.number }, initial_inventory: "1", initial_registered_on: 1.day.from_now.to_date.iso8601
      }
      expect(response).to have_http_status(:unprocessable_content)
      expect(master_bl.reload.initial_registered_on).to eq(Date.new(2020, 1, 2))
      expect(snapshot.reload.source_date).to eq(Date.new(2020, 1, 2))

      patch master_bl_path(master_bl), params: { master_bl: { number: master_bl.number }, initial_inventory: "1" }
      expect(master_bl.reload.initial_registered_on).to eq(Date.new(2020, 1, 2))
      expect(snapshot.reload.source_date).to eq(Date.new(2020, 1, 2))
    end

    it "does not allow a client to modify the historical date" do
      sign_out admin
      sign_in create(:user, :cliente, client: client)
      patch master_bl_path(master_bl), params: {
        master_bl: { number: master_bl.number }, initial_inventory: "1", initial_registered_on: "2021-03-04"
      }
      expect(master_bl.reload.initial_registered_on).to eq(Date.new(2020, 1, 2))
      expect(snapshot.reload.source_date).to eq(Date.new(2020, 1, 2))
    end
  end
end
