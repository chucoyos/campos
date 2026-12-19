require "rails_helper"

RSpec.describe "Confirmación de capturas del MBL", type: :request do
  let(:master_bl) { create(:master_bl) }
  let(:admin) { create(:user, :admin) }

  def capture(master_bl:, status: :draft, initial: false, items: true)
    container = create(:container, :with_master_bl, master_bl: master_bl)
    manifest = create(:cargo_manifest, container: container, client: master_bl.client, initial_inventory: initial)
    create(:cargo_item, cargo_manifest: manifest) if items
    manifest.confirm_by!(admin) if status == :confirmed
    manifest
  end

  def token
    get master_bl_path(master_bl)
    Nokogiri::HTML(response.body).at_css('input[name="confirmation_token"]')&.[]("value")
  end

  it "confirms all ordinary captures atomically, recording each user and excluding initial inventory" do
    sign_in admin
    first = capture(master_bl: master_bl)
    second = capture(master_bl: master_bl)
    confirmed = capture(master_bl: master_bl, status: :confirmed)
    initial = capture(master_bl: master_bl, initial: true)
    reviewed = token
    expect(response.body).to include(initial.container.number, "Inventario inicial excluido")
    previous_events = confirmed.events.count

    patch confirm_cargo_master_bl_path(master_bl), params: { confirmation_token: reviewed }

    expect(response).to redirect_to(master_bl_path(master_bl))
    expect(flash[:notice]).to include(initial.container.number, "Inventario inicial excluido")
    [ first, second ].each do |manifest|
      expect(manifest.reload).to be_confirmed
      expect(manifest.events.last).to have_attributes(event: "confirm", user: admin)
      expect(manifest.confirmed_at).to be_present
    end
    expect(confirmed.reload.events.count).to eq(previous_events)
    expect(initial.reload).to be_draft
    follow_redirect!
    expect(response.body).to include('id="bulk-cargo-title"', initial.container.number)
  end

  it "blocks all confirmations when a container has no capture or a capture is empty" do
    sign_in admin
    ready = capture(master_bl: master_bl)
    empty = capture(master_bl: master_bl, items: false)
    missing = create(:container, :with_master_bl, master_bl: master_bl)
    reviewed = token
    expect(response.body).to include(empty.container.number, missing.number)

    patch confirm_cargo_master_bl_path(master_bl), params: { confirmation_token: reviewed }

    expect(ready.reload).to be_draft
    expect(ready.events).to be_empty
    expect(flash[:alert]).to include(empty.container.number, missing.number)
  end

  it "rejects a stale summary and leaves captures unchanged" do
    sign_in admin
    ready = capture(master_bl: master_bl)
    reviewed = token
    create(:cargo_item, cargo_manifest: ready)

    patch confirm_cargo_master_bl_path(master_bl), params: { confirmation_token: reviewed }

    expect(ready.reload).to be_draft
    expect(ready.events).to be_empty
    expect(flash[:alert]).to eq(I18n.t("master_bls.bulk_confirmation.stale"))
  end

  it "rolls back earlier confirmations and their events if a later transition fails" do
    sign_in admin
    first = capture(master_bl: master_bl)
    second = capture(master_bl: master_bl)
    reviewed = token
    allow_any_instance_of(CargoManifest).to receive(:confirm_by!).and_wrap_original do |original, user|
      raise ActiveRecord::RecordInvalid, original.receiver if original.receiver.id == second.id
      original.call(user)
    end

    patch confirm_cargo_master_bl_path(master_bl), params: { confirmation_token: reviewed }

    expect(first.reload).to be_draft
    expect(second.reload).to be_draft
    expect(first.events).to be_empty
    expect(flash[:alert]).to include("No se confirmó ninguna captura")
  end

  it "allows the owner and denies another client" do
    owner = create(:user, :cliente, client: master_bl.client)
    ready = capture(master_bl: master_bl)
    sign_in owner
    reviewed = token
    patch confirm_cargo_master_bl_path(master_bl), params: { confirmation_token: reviewed }
    expect(ready.reload).to be_confirmed
    expect(ready.events.last.user).to eq(owner)

    sign_out owner
    sign_in create(:user, :cliente)
    patch confirm_cargo_master_bl_path(master_bl), params: { confirmation_token: reviewed }
    expect(response).not_to have_http_status(:success)
    expect(ready.events.count).to eq(1)
  end

  it "rejects a tampered token" do
    sign_in admin
    ready = capture(master_bl: master_bl)
    patch confirm_cargo_master_bl_path(master_bl), params: { confirmation_token: "inválido" }
    expect(ready.reload).to be_draft
    expect(flash[:alert]).to eq(I18n.t("master_bls.bulk_confirmation.stale"))
  end

  it "hides the section when all captures are confirmed without allowing duplicate events" do
    sign_in admin
    confirmed = capture(master_bl: master_bl, status: :confirmed)
    get master_bl_path(master_bl)
    expect(response.body).not_to include('id="bulk-cargo-title"')
    reviewed = MasterBlCargoConfirmation.new(master_bl: master_bl, user: admin).preview[:token]

    expect do
      patch confirm_cargo_master_bl_path(master_bl), params: { confirmation_token: reviewed }
    end.not_to change(CargoManifestEvent, :count)
    expect(flash[:notice]).to eq(I18n.t("master_bls.bulk_confirmation.none"))
    expect(confirmed.reload).to be_confirmed
  end

  it "hides the section after bulk confirmation and shows it again if a capture is reopened" do
    sign_in admin
    manifest = capture(master_bl: master_bl)
    reviewed = token
    expect(response.body).to include('id="bulk-cargo-title"')

    patch confirm_cargo_master_bl_path(master_bl), params: { confirmation_token: reviewed }
    follow_redirect!
    expect(response.body).not_to include('id="bulk-cargo-title"')

    patch reopen_cargo_manifest_path(manifest)
    get master_bl_path(master_bl)
    expect(response.body).to include('id="bulk-cargo-title"')
  end

  it "rejects a client when the MBL closes after the preview" do
    owner = create(:user, :cliente, client: master_bl.client)
    ready = capture(master_bl: master_bl)
    sign_in owner
    reviewed = token
    ready.container.llenar!

    patch confirm_cargo_master_bl_path(master_bl), params: { confirmation_token: reviewed }

    expect(ready.reload).to be_draft
    expect(ready.events).to be_empty
  end

  it "rejects a token issued to a different authorized user" do
    sign_in admin
    ready = capture(master_bl: master_bl)
    reviewed = token
    sign_out admin
    sign_in create(:user, :admin)

    patch confirm_cargo_master_bl_path(master_bl), params: { confirmation_token: reviewed }

    expect(ready.reload).to be_draft
    expect(flash[:alert]).to eq(I18n.t("master_bls.bulk_confirmation.stale"))
  end

  it "rejects a preview if another container was added" do
    sign_in admin
    ready = capture(master_bl: master_bl)
    reviewed = token
    create(:container, :with_master_bl, master_bl: master_bl)

    patch confirm_cargo_master_bl_path(master_bl), params: { confirmation_token: reviewed }

    expect(ready.reload).to be_draft
    expect(flash[:alert]).to eq(I18n.t("master_bls.bulk_confirmation.stale"))
  end

  it "still permits deleting a draft, but not a capture confirmed in bulk" do
    sign_in admin
    draft = capture(master_bl: master_bl)
    delete cargo_manifest_path(draft)
    expect(CargoManifest.exists?(draft.id)).to be false

    ready = capture(master_bl: master_bl)
    draft.container.reload.destroy!
    reviewed = token
    patch confirm_cargo_master_bl_path(master_bl), params: { confirmation_token: reviewed }
    delete cargo_manifest_path(ready)

    expect(ready.reload).to be_confirmed
    expect(ready.events.count).to eq(1)
  end
end
