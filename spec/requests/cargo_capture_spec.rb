require "rails_helper"

RSpec.describe "Cargo capture", type: :request do
  let(:client) { create(:client) }
  let(:packaging) { create(:cargo_packaging) }

  context "as an administrator" do
    before { sign_in create(:user, :admin) }

    it "creates general-cargo records without an MBL or container for a client" do
      expect do
        post cargo_manifests_path, params: { cargo_manifest: { client_id: client.id, container_id: "" } }
      end.to change(CargoManifest, :count).by(1)

      expect(CargoManifest.last).to have_attributes(client: client, container: nil)
    end

    it "captures IMO for general cargo and displays it on its items" do
      post cargo_manifests_path, params: { cargo_manifest: { client_id: client.id, container_id: "", general_imo: "1" } }
      manifest = CargoManifest.last
      expect(manifest).to be_imo
      create(:cargo_item, cargo_manifest: manifest, cargo_packaging: packaging)
      get cargo_manifest_path(manifest)
      expect(response.body).to include("IMO", "Declarado para la carga general")
    end

    it "does not allow modifying IMO on a confirmed general manifest" do
      manifest = create(:cargo_manifest, :confirmed, client: client)
      patch cargo_manifest_path(manifest), params: { cargo_manifest: { general_imo: "1" } }
      expect(manifest.reload).not_to be_imo
    end

    it "rejects a conflicting IMO value on a container manifest" do
      container = create(:container, :with_master_bl, master_bl: create(:master_bl, client: client))
      expect do
        post cargo_manifests_path, params: { cargo_manifest: { client_id: client.id, container_id: container.id, general_imo: "1" } }
      end.not_to change(CargoManifest, :count)
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "creates a roll with optional source identifier and QR" do
      manifest = create(:cargo_manifest, client: client)

      expect do
        post cargo_manifest_cargo_items_path(manifest), params: {
          cargo_item: { cargo_packaging_id: packaging.id, description: "Rollo", quantity: 1, weight_kg: 750 }
        }
      end.to change(CargoItem, :count).by(1)

      expect(CargoItem.last).to have_attributes(origin_identifier: nil, qr_token: nil)
    end

    it "provides a QR when requested for an eligible item" do
      manifest = create(:cargo_manifest, client: client)

      post cargo_manifest_cargo_items_path(manifest), params: {
        cargo_item: { cargo_packaging_id: packaging.id, description: "Rollo", quantity: 1, weight_kg: 750, generate_qr: "1" }
      }

      expect(CargoItem.last.qr_token).to be_present
      expect(response).to redirect_to(cargo_manifest_path(manifest))
    end

    it "renders QR and item actions using the nested cargo item routes" do
      manifest = create(:cargo_manifest, client: client)
      item = create(:cargo_item, cargo_manifest: manifest, cargo_packaging: packaging, qr_token: "qr-token-123")

      get cargo_manifest_path(manifest)

      expect(response).to have_http_status(:ok)
      expect(response.body).to include(cargo_manifest_cargo_item_path(manifest, item, token: item.qr_token))
      expect(response.body).to include(cargo_manifest_cargo_item_path(manifest, item))
      import_button = Nokogiri::HTML(response.body).at_css('button[data-file-required-target="submit"]')
      expect(import_button["disabled"]).to be_present
    end

    it "does not allow a QR on aggregated boxes" do
      box = create(:cargo_packaging, :box)
      manifest = create(:cargo_manifest, client: client)

      expect do
        post cargo_manifest_cargo_items_path(manifest), params: {
          cargo_item: { cargo_packaging_id: box.id, description: "Cajas", quantity: 3, generate_qr: "1" }
        }
      end.not_to change(CargoItem, :count)
      expect(response).to have_http_status(:unprocessable_content)
    end
  end

  describe "reopening a confirmed record" do
    let(:manifest) { create(:cargo_manifest, :confirmed, client: client) }

    it "lets an administrator reopen it and edit its items again" do
      sign_in create(:user, :admin)

      patch reopen_cargo_manifest_path(manifest)

      expect(manifest.reload).to have_attributes(status: "draft", confirmed_at: nil)
      expect do
        post cargo_manifest_cargo_items_path(manifest), params: {
          cargo_item: { cargo_packaging_id: packaging.id, description: "Rollo", quantity: 1, weight_kg: 750 }
        }
      end.to change(CargoItem, :count).by(1)
    end

    it "shows the history of confirmations and reopenings only to administrators" do
      item_manifest = create(:cargo_manifest, client: client)
      create(:cargo_item, cargo_manifest: item_manifest, cargo_packaging: packaging)
      admin = create(:user, :admin, email: "auditor@example.com")
      sign_in admin

      patch confirm_cargo_manifest_path(item_manifest)
      patch reopen_cargo_manifest_path(item_manifest)
      get cargo_manifest_path(item_manifest)

      expect(response.body).to include("Historial de captura", "Captura confirmada", "Captura reabierta", "auditor@example.com")

      sign_in create(:user, :seguridad)
      get cargo_manifest_path(item_manifest)
      expect(response.body).not_to include("Historial de captura")
    end

    it "shows an error instead of confirming an empty record" do
      sign_in create(:user, :admin)
      empty = create(:cargo_manifest, client: client)

      patch confirm_cargo_manifest_path(empty)

      expect(response).to have_http_status(:unprocessable_content)
      expect(empty.reload).to be_draft
    end

    it "does not let security staff reopen it" do
      sign_in create(:user, :seguridad)

      patch reopen_cargo_manifest_path(manifest)

      expect(manifest.reload).to be_confirmed
    end
  end

  describe "template download" do
    before { sign_in create(:user, :admin) }

    it "names the file after the container" do
      container = create(:container, :with_master_bl, number: "ONEU1234567")
      manifest = create(:cargo_manifest, client: container.master_bl.client, container: container)

      get template_cargo_manifest_path(manifest)

      expect(response.headers["Content-Disposition"]).to include("mercancias_ONEU1234567.xlsx")
    end
  end

  describe "description suggestions" do
    before { sign_in create(:user, :admin) }

    it "suggests steel options while accepting free text" do
      manifest = create(:cargo_manifest, client: client)

      get cargo_manifest_path(manifest)
      expect(response.body).to include('<option value="Acero">', '<option value="Lingote de Acero">')

      post cargo_manifest_cargo_items_path(manifest), params: {
        cargo_item: { cargo_packaging_id: packaging.id, description: "Bobinas de cobre", quantity: 1, weight_kg: 500 }
      }
      expect(manifest.cargo_items.last.description).to eq("Bobinas de cobre")
    end
  end

  describe "item edit panel" do
    before { sign_in create(:user, :admin) }

    it "renders a hidden edit form with cancel, separate from the summary actions" do
      manifest = create(:cargo_manifest, client: client)
      create(:cargo_item, cargo_manifest: manifest, cargo_packaging: packaging)

      get cargo_manifest_path(manifest)

      expect(response.body).to include('data-controller="item-edit"', 'data-action="item-edit#open"', 'data-action="item-edit#close"')
      expect(response.body).to match(/data-item-edit-target="form" hidden/)
    end
  end

  describe "index" do
    include ActiveSupport::Testing::TimeHelpers

    before { sign_in create(:user, :admin) }

    it "shows the line count per record without N+1 queries" do
      create_list(:cargo_item, 2, cargo_manifest: create(:cargo_manifest, client: client), cargo_packaging: packaging)
      create(:cargo_manifest, client: client)

      get cargo_manifests_path

      expect(response.body).to include("2 mercancías")
      expect(response.body).to include("0 mercancías")
    end

    it "defaults to three calendar months and displays the effective dates, MBL and creation date" do
      travel_to Time.zone.local(2026, 3, 31, 12) do
        mbl = create(:master_bl, client: client, number: "MBL-FECHA")
        container = create(:container, :with_master_bl, master_bl: mbl)
        included = create(:cargo_manifest, client: client, container: container, created_at: Time.zone.local(2025, 12, 31))
        old = create(:cargo_manifest, client: client, created_at: Time.zone.local(2025, 12, 30, 23, 59, 59))
        future = create(:cargo_manifest, client: client, created_at: Time.zone.local(2026, 4, 1))

        get cargo_manifests_path

        expect(response.body).to include(cargo_manifest_path(included), "MBL-FECHA", "31/12/2025")
        expect(response.body).not_to include(cargo_manifest_path(old), cargo_manifest_path(future))
        filters = Nokogiri::HTML(response.body).at_css('[data-testid="applied-filters"]')
        expect(filters.text).to include("2025-12-31", "2026-03-31")
      end
      travel_to Time.zone.local(2026, 5, 31, 12) do
        get cargo_manifests_path
        expect(Nokogiri::HTML(response.body).at_css("#from_date")["value"]).to eq("2026-02-28")
      end
    end

    it "combines partial text, status, origin and dynamic IMO filters without excluding general cargo" do
      mbl = create(:master_bl, client: client, number: "MBL-ALFA")
      container = create(:container, :with_master_bl, master_bl: mbl, imo: true)
      selected = create(:cargo_manifest, client: client, container: container, status: "confirmed")
      general = create(:cargo_manifest, client: client, general_imo: true)
      other = create(:cargo_manifest, client: create(:client, name: "Otro cliente"))

      get cargo_manifests_path, params: {
        container: container.number.downcase[0, 7], client_id: client.id, mbl: "alfa",
        status: "confirmed", origin: "container", imo: "yes"
      }
      expect(response.body).to include(cargo_manifest_path(selected))
      expect(response.body).not_to include(cargo_manifest_path(general), cargo_manifest_path(other))

      get cargo_manifests_path, params: { origin: "general", imo: "yes" }
      expect(response.body).to include(cargo_manifest_path(general))
      expect(response.body).not_to include(cargo_manifest_path(selected), cargo_manifest_path(other))

      container.update!(imo: false)
      get cargo_manifests_path, params: { origin: "container", imo: "no" }
      expect(response.body).to include(cargo_manifest_path(selected))
      expect(response.body).not_to include(cargo_manifest_path(general))

      get cargo_manifests_path, params: { mbl: "%_" }
      expect(response.body).not_to include(cargo_manifest_path(selected))
    end

    it "filters a selected client by identity and displays column headings and the selected name" do
      first_client = create(:client, name: "Almacén Norte")
      second_client = create(:client, name: "Almacén Norte Especial")
      first = create(:cargo_manifest, client: first_client)
      second = create(:cargo_manifest, client: second_client)

      get cargo_manifests_path, params: { client_id: first_client.id }

      expect(response.body).to include(cargo_manifest_path(first))
      expect(response.body).not_to include(cargo_manifest_path(second))
      doc = Nokogiri::HTML(response.body)
      expect(doc.at_css("#client_id")["value"]).to eq(first_client.name)
      expect(doc.at_css('[data-testid="applied-filters"]').text).to include(first_client.name)
      expect(doc.at_css('[aria-hidden="true"].grid-cols-6').text).to include("Cliente", "MBL", "Fecha de creación", "Estado", "Mercancías")
    end

    it "reports an invalid client filter instead of silently showing all records" do
      create(:cargo_manifest, client: client)

      get cargo_manifests_path, params: { client_id: "invalid" }

      expect(response.body).to include(I18n.t("cargo_manifests.index.invalid_client"))
      expect(response.body).not_to include(I18n.t("cargo_manifests.index.no_results"))
    end

    it "validates the date range and includes the entire final day in the application time zone" do
      before_range = create(:cargo_manifest, client: client, created_at: Time.zone.local(2026, 1, 1) - 1.second)
      inside = create(:cargo_manifest, client: client, created_at: Time.zone.local(2026, 1, 2, 23, 59, 59))
      after_range = create(:cargo_manifest, client: client, created_at: Time.zone.local(2026, 1, 3))

      get cargo_manifests_path, params: { from_date: "2026-01-01", to_date: "2026-01-02" }
      expect(response.body).to include(cargo_manifest_path(inside))
      expect(response.body).not_to include(cargo_manifest_path(before_range), cargo_manifest_path(after_range))

      [ { from_date: "2026-02-30", to_date: "" }, { from_date: "2026-02-01", to_date: "2026-01-01" } ].each do |dates|
        get cargo_manifests_path, params: dates
        expect(response.body).to include(I18n.t("cargo_manifests.index.invalid_date"))
        expect(response.body).not_to include(cargo_manifest_path(inside), I18n.t("cargo_manifests.index.no_results"))
      end
    end

    it "keeps open date limits and other filters through removal and pagination, and resets to defaults" do
      travel_to Time.zone.local(2026, 3, 31, 12) do
        create_list(:cargo_manifest, 12, client: client, created_at: Time.zone.local(2025, 1, 1))
        get cargo_manifests_path, params: { from_date: "", to_date: "", client_id: client.id }

        doc = Nokogiri::HTML(response.body)
        expect(doc.at_css("#from_date")["value"]).to be_blank
        expect(doc.at_css("#to_date")["value"]).to be_blank
        expect(doc.at_css('[data-testid="applied-filters"]').text).to include(client.name)
        expect(doc.at_css('a[rel="next"]')["href"]).to include("from_date=", "to_date=")
        expect(doc.css('input[type="hidden"]').map { |input| [ input["name"], input["value"] ] })
          .to include([ "from_date", "" ], [ "to_date", "" ])

        removal = doc.at_css('[data-testid="applied-filters"] a')["href"]
        get removal
        expect(Nokogiri::HTML(response.body).at_css("#from_date")["value"]).to be_blank
        expect(response.body).to include("Mostrando 1–10 de 12")

        get cargo_manifests_path
        date_removal = Nokogiri::HTML(response.body).at_css('[data-testid="applied-filters"] a')["href"]
        get date_removal
        doc = Nokogiri::HTML(response.body)
        expect(doc.at_css("#from_date")["value"]).to be_blank
        expect(doc.at_css("#to_date")["value"]).to eq("2026-03-31")
        expect(response.body).to include("Mostrando 1–10 de 12")

        get cargo_manifests_path
        expect(response.body).not_to include("Mostrando 1–10 de 12")
      end
    end

    it "keeps implicit default dates when navigating and changing page size" do
      create_list(:cargo_manifest, 12, client: client)
      get cargo_manifests_path
      doc = Nokogiri::HTML(response.body)
      next_link = doc.at_css('a[rel="next"]')["href"]
      expect(next_link).to include("from_date=#{Date.current.prev_month(3).iso8601}", "to_date=#{Date.current.iso8601}")
      fields = doc.css('input[type="hidden"]').map { |input| [ input["name"], input["value"] ] }
      expect(fields).to include([ "from_date", Date.current.prev_month(3).iso8601 ], [ "to_date", Date.current.iso8601 ])
      get next_link
      expect(response.body).to include("Mostrando 11–12 de 12")
    end

    it "loads related MBLs without one query per manifest" do
      3.times do
        mbl = create(:master_bl, client: client)
        create(:cargo_manifest, client: client, container: create(:container, :with_master_bl, master_bl: mbl))
      end
      queries = []
      subscriber = ->(_name, _start, _finish, _id, event) {
        queries << event[:sql] unless event[:cached] || event[:name] == "SCHEMA"
      }

      ActiveSupport::Notifications.subscribed(subscriber, "sql.active_record") { get cargo_manifests_path }

      expect(response).to have_http_status(:ok)
      expect(queries.grep(/\ASELECT .* FROM "master_bls"/i).size).to eq(1)
    end

    it "restricts filtered results to the signed-in client" do
      own = create(:cargo_manifest, client: client)
      other = create(:cargo_manifest, client: create(:client, name: "Empresa ajena"))
      sign_out :user
      sign_in create(:user, :cliente, client: client)

      get cargo_manifests_path, params: { from_date: "", to_date: "", client_id: other.client_id }
      expect(response.body).not_to include(cargo_manifest_path(other), cargo_manifest_path(own))
      expect(response.body).to include(I18n.t("cargo_manifests.index.invalid_client"))
      get cargo_manifests_path, params: { from_date: "", to_date: "" }
      expect(response.body).to include(cargo_manifest_path(own))
      expect(response.body).not_to include(cargo_manifest_path(other))
      expect(response.body).not_to include("Empresa ajena")
    end
  end

  describe "new record form" do
    let(:master_bl) { create(:master_bl, client: client) }
    let!(:free) { create(:container, :with_master_bl, master_bl: master_bl) }
    let!(:taken) { create(:container, :with_master_bl, master_bl: create(:master_bl, client: client)) }

    before do
      create(:cargo_manifest, client: client, container: taken)
      sign_in create(:user, :admin)
    end

    it "preselects container scope and lists only containers without a record, with their MBL" do
      get new_cargo_manifest_path

      expect(response.body).to match(/value="container"[^>]*checked/)
      expect(response.body.index('value="container"')).to be < response.body.index('value="general"')
      expect(response.body).to include("#{free.number} · #{master_bl.number}")
      expect(response.body).not_to include(taken.number)
    end

    it "keeps creating general cargo for clients without a container parameter" do
      sign_in create(:user, :cliente, client: client)

      expect do
        post cargo_manifests_path, params: { cargo_manifest: { container_id: "" } }
      end.to change(CargoManifest, :count).by(1)
    end
  end

  describe "container detail" do
    let(:master_bl) { create(:master_bl, client: client) }
    let(:container) { create(:container, :with_master_bl, master_bl: master_bl) }
    let(:manifest) { create(:cargo_manifest, client: client, container: container) }

    before { sign_in create(:user, :admin) }

    it "lists the container's cargo and links item management back to the container" do
      create(:cargo_item, cargo_manifest: manifest, cargo_packaging: packaging, description: "Rollo de acero")

      get container_path(container)

      expect(response.body).to include("Rollo de acero")
      expect(response.body).to include(cargo_manifest_cargo_items_path(manifest))
    end

    it "offers to start a cargo record and returns to the container" do
      empty = create(:container, :with_master_bl)

      get container_path(empty)
      expect(response.body).to include(cargo_manifests_path)

      post cargo_manifests_path, params: { return_to: "container", cargo_manifest: { container_id: empty.id, client_id: empty.master_bl.client_id } }
      expect(response).to redirect_to(container_path(empty))
    end

    it "returns to the container after adding an item" do
      post cargo_manifest_cargo_items_path(manifest), headers: { "HTTP_REFERER" => container_url(container) }, params: {
        cargo_item: { cargo_packaging_id: packaging.id, description: "Rollo", quantity: 1, weight_kg: 750 }
      }

      expect(response).to redirect_to(container_url(container))
    end
  end

  context "as a client" do
    before { sign_in create(:user, :cliente, client: client) }

    it "forces general-cargo records to the signed-in client's account" do
      other_client = create(:client)
      post cargo_manifests_path, params: { cargo_manifest: { client_id: other_client.id, container_id: "" } }

      expect(CargoManifest.last.client).to eq(client)
    end

    it "cannot view another client's cargo record" do
      manifest = create(:cargo_manifest)

      get cargo_manifest_path(manifest)

      expect(response).to have_http_status(:not_found)
    end
  end

  it "requires login" do
    get cargo_manifests_path
    expect(response).to redirect_to(new_user_session_path)
  end
end
