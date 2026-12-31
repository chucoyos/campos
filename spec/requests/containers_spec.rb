require "rails_helper"

RSpec.describe "Containers", type: :request do
  include ActiveSupport::Testing::TimeHelpers

  let!(:record) { create(:container, :with_master_bl) }
  let(:master_bl) { create(:master_bl) }

  context "as admin" do
    before { sign_in create(:user, :admin) }

    it "lists and shows records" do
      get containers_path
      expect(response.body).to include(record.number, container_path(record))
      get container_path(record)
      expect(response.body).to include(record.number)
    end

    let(:client) { create(:client) }

    it "agrupa ver, editar y eliminar en un menú de acciones" do
      container = create(:container)
      get containers_path
      doc = Nokogiri::HTML(response.body)
      menu = doc.at_css("[data-controller='row-actions']")
      expect(menu.at_css("a[href='#{container_path(container)}']")).to be_present
      expect(menu.at_css("a[href='#{edit_container_path(container)}']")).to be_present
      expect(menu.at_css("form[action='#{container_path(container)}'] input[value='delete']")).to be_present
    end

    it "lista primero los contenedores más recientes" do
      old = create(:container, created_at: 2.days.ago)
      recent = create(:container, created_at: 1.hour.ago)
      get containers_path
      expect(response.body.index(recent.number)).to be < response.body.index(old.number)
    end

    it "limita inicialmente el listado al último mes calendario completo por fecha local" do
      travel_to Time.zone.local(2026, 3, 31, 12) do
        before_range = create(:container, created_at: Time.zone.local(2026, 2, 28) - 1.second)
        first = create(:container, created_at: Time.zone.local(2026, 2, 28))
        last = create(:container, created_at: Time.zone.local(2026, 3, 31, 23, 59, 59))
        after_range = create(:container, created_at: Time.zone.local(2026, 4, 1))

        get containers_path

        expect(response.body).to include(container_path(first), container_path(last))
        expect(response.body).not_to include(container_path(before_range), container_path(after_range))
        doc = Nokogiri::HTML(response.body)
        expect(doc.at_css("#from_date")["value"]).to eq("2026-02-28")
        expect(doc.at_css("#to_date")["value"]).to eq("2026-03-31")
        expect(doc.at_css('[data-testid="applied-filters"]').text).to include("2026-02-28", "2026-03-31")
      end
    end

    it "combina fechas personalizadas con otros filtros y restablece el rango al limpiar" do
      travel_to Time.zone.local(2026, 3, 31, 12) do
        old = create(:container, created_at: Time.zone.local(2026, 1, 15))
        recent = create(:container, created_at: Time.zone.local(2026, 3, 15))

        get containers_path, params: { from_date: "2026-01-01", to_date: "2026-01-31", q: old.number }
        expect(response.body).to include(container_path(old))
        expect(response.body).not_to include(container_path(recent))
        clear_link = Nokogiri::HTML(response.body).at_css('a[aria-label="Limpiar filtros"]')["href"]

        get clear_link
        expect(response.body).to include(container_path(recent))
        expect(response.body).not_to include(container_path(old))
        expect(Nokogiri::HTML(response.body).at_css("#from_date")["value"]).to eq("2026-02-28")

        removal = Nokogiri::HTML(response.body).at_css('a[aria-label="Quitar filtro Creación desde"]')["href"]
        get removal
        expect(response.body).to include(container_path(old), container_path(recent))
        expect(Nokogiri::HTML(response.body).at_css("#to_date")["value"]).to eq("2026-03-31")

        get containers_path, params: { from_date: "", to_date: "" }
        expect(response.body).to include(container_path(old), container_path(recent))
        removal = Nokogiri::HTML(response.body).at_css('a[aria-label="Limpiar filtros"]')["href"]
        get removal
        expect(response.body).not_to include(container_path(old))
      end
    end

    it "rechaza fechas inválidas o invertidas sin mostrar resultados no filtrados" do
      [ { from_date: "2026-02-30", to_date: "" }, { from_date: "2026-03-01", to_date: "2026-02-01" } ].each do |dates|
        get containers_path, params: dates

        expect(response.body).to include(I18n.t("containers.index.invalid_date"))
        expect(response.body).not_to include(container_path(record))
      end
    end

    it "conserva el rango inicial al paginar y al cambiar el tamaño de página" do
      create_list(:container, 12)
      get containers_path
      doc = Nokogiri::HTML(response.body)
      next_link = doc.at_css('a[rel="next"]')["href"]
      expect(next_link).to include("from_date=#{Date.current.prev_month.iso8601}", "to_date=#{Date.current.iso8601}")
      fields = doc.css('input[type="hidden"]').map { |input| [ input["name"], input["value"] ] }
      expect(fields).to include([ "from_date", Date.current.prev_month.iso8601 ], [ "to_date", Date.current.iso8601 ])
      get next_link
      expect(response.body).to include("Mostrando 11–")
    end

    it "creates a record without MBL" do
      expect { post containers_path, params: { container: { number: "msku1234567", size: 40, container_type: "hq", category: "exp", status: "vacio", client_id: client.id } } }.to change(Container, :count).by(1)
      expect(Container.last).to have_attributes(number: "MSKU1234567", size: 40, container_type: "hq", category: "exp", status: "vacio", master_bl: nil, client_id: client.id)
      expect(flash[:notice]).to eq(I18n.t("flash.containers.create"))
      expect(response).to redirect_to(container_path(Container.last))

      follow_redirect!
      expect(response.body).not_to include(I18n.t("cargo_manifests.show.items_title"))
    end

    it "captures and displays IMO for standalone and MBL containers" do
      post containers_path, params: { container: { number: "MSKU1234567", size: 20, container_type: "standard", category: "imp", status: "lleno", client_id: client.id, imo: "1" } }
      expect(Container.last).to be_imo
      get container_path(Container.last)
      expect(response.body).to include("IMO")

      post containers_path, params: { container: { number: "MSKU7654321", size: 20, container_type: "standard", category: "imp", master_bl_id: master_bl.id, imo: "1" } }
      expect(Container.last).to be_imo
    end

    it "creates a record linked to an MBL as activo" do
      post containers_path, params: { container: { number: "MSKU7654321", size: 20, container_type: "standard", category: "imp", status: "vacio", master_bl_id: master_bl.id } }
      expect(Container.last).to have_attributes(master_bl: master_bl, status: "activo", category: "imp")
      expect(response).to redirect_to(master_bl)
    end

    it "rejects an invalid number format" do
      expect { post containers_path, params: { container: { number: "ABC123", size: 20, container_type: "standard" } } }.not_to change(Container, :count)
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "requires an explicit status without MBL" do
      get new_container_path
      expect(response.body).to include(I18n.t("containers.form.status_prompt"))
      expect(response.body).not_to match(/<option selected="selected" value="(lleno|vacio)"/)
      expect { post containers_path, params: { container: { number: "MSKU3333333", size: 20, container_type: "standard", status: "" } } }.not_to change(Container, :count)
    end

    it "rejects creating a container without category" do
      expect {
        post containers_path, params: {
          container: { number: "MSKU3333344", size: 20, container_type: "standard", status: "lleno", client_id: client.id }
        }
      }.not_to change(Container, :count)
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include("Categoría")
    end

    it "offers only the standalone form on the generic new route" do
      get new_container_path
      expect(response.body).not_to include('name="container[master_bl_id]"')
      expect(response.body).to include(I18n.t("containers.new.standalone_title"))
      expect(response.body).to match(/<option selected="selected" value="40"/)
      expect(response.body).to include('name="container[client_id]"', 'name="container[status]"')
      expect(response.body).to include('name="container[category]"', 'required="required"')
      categories = Nokogiri::HTML(response.body).css('select[name="container[category]"] option').map { |option| option["value"] }.compact_blank
      expect(categories).to eq(%w[imp exp not_applicable empty])
      expect(response.body).to include("Imp", "Exp", "N/A", "Empty")
      field_names = Nokogiri::HTML(response.body).css("input[name^='container['], select[name^='container[']").map { |field| field["name"] }
      expect(field_names.first(4)).to eq(%w[container[number] container[container_type] container[size] container[category]])
      types = Nokogiri::HTML(response.body).css('select[name="container[container_type]"] option').map { |option| option["value"] }
      expect(types).to eq(%w[standard hq fr rz ot tk])
      expect(response.body).to include("DC", "HC", "FR", "RZ", "OT", "TK")
    end

    it "creates each supported container type" do
      %w[standard hq fr rz ot tk].each_with_index do |type, index|
        post containers_path, params: {
          container: { number: "MSKU12345#{format('%02d', index)}", size: 20, container_type: type, category: "imp",
                       status: "vacio", client_id: client.id }
        }
        expect(response).to redirect_to(container_path(Container.order(:id).last))
        expect(Container.order(:id).last.container_type).to eq(type)
      end
    end

    it "creates containers of an MBL from its detail link with a fixed MBL and no status" do
      get new_container_path(container: { master_bl_id: master_bl.id })
      expect(response.body).to match(/<input[^>]*name="container\[master_bl_id\]"[^>]*type="hidden"|<input[^>]*type="hidden"[^>]*name="container\[master_bl_id\]"/)
      expect(response.body).to include(%(value="#{master_bl.id}"), master_bl.number)
      expect(response.body).not_to include('name="container[status]"', 'name="container[client_id]"')
      expect(response.body).to include('name="container[category]"', 'required="required"')
    end

    it "rejects an invalid status without MBL" do
      expect { post containers_path, params: { container: { number: "MSKU1111111", size: 20, container_type: "standard", status: "entregado" } } }.not_to change(Container, :count)
    end

    it "lets the admin correct the status in any direction while the container is outside the yard" do
      patch container_path(record), params: { container: { status: "vacio" } }
      expect(record.reload).to be_vacio
      patch container_path(record), params: { container: { status: "entregado" } }
      expect(record.reload).to be_entregado
      patch container_path(record), params: { container: { status: "lleno" } }
      expect(record.reload).to be_lleno
    end

    it "blocks activo and entregado while the container is in a yard position" do
      slot = create(:yard_slot)
      record.update!(current_yard_slot: slot)
      record.llenar!
      patch container_path(record), params: { container: { size: 40, status: "entregado" } }
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).not_to include("translation missing", "Translation missing")
      expect(response.body).to include("siga en una posición de patio")
      expect(record.reload).to be_lleno
      expect(record.size).not_to eq(40)
      patch container_path(record), params: { container: { status: "activo" } }
      expect(record.reload).to be_lleno
      patch container_path(record), params: { container: { status: "vacio" } }
      expect(record.reload).to be_vacio
    end

    it "lets the admin switch a container without MBL between lleno and vacio only" do
      standalone = create(:container)
      patch container_path(standalone), params: { container: { status: "vacio" } }
      expect(standalone.reload).to be_vacio
      patch container_path(standalone), params: { container: { status: "entregado" } }
      expect(standalone.reload).to be_vacio
      patch container_path(record), params: { container: { status: "inventado" } }
      expect(record.reload).to be_activo
    end

    it "shows the status dropdown in edit with the statuses allowed for each kind" do
      get edit_container_path(record)
      expect(response.body).to include(I18n.t("containers.form.status_edit_hint"), "Entregado")
      get edit_container_path(create(:container))
      expect(response.body).to include(I18n.t("containers.form.status_edit_hint"))
      expect(response.body).not_to include('value="entregado"')
    end


    it "updates and deletes" do
      patch container_path(record), params: { container: { size: 40 } }
      expect(record.reload.size).to eq(40)
      expect { delete container_path(record) }.to change(Container, :count).by(-1)
      expect(flash[:notice]).to eq(I18n.t("flash.containers.destroy"))
    end

    it "reports that a container with a cargo capture cannot be deleted" do
      create(:cargo_manifest, container: record, client: record.master_bl.client)

      expect { delete container_path(record) }.not_to change(Container, :count)
      expect(response).to redirect_to(container_path(record))
      expect(flash[:alert]).to include("captura de mercancías")
      expect(flash[:notice]).to be_nil
      follow_redirect!
      expect(response.body).to include("captura de mercancías")
    end

    it "reports dependent assignments in Spanish" do
      create(:container_assignment, container: record)

      expect { delete container_path(record) }.not_to change(Container, :count)
      expect(flash[:alert]).to include("asignaciones")
      expect(flash[:notice]).to be_nil
    end

    it "reports database references that prevent deletion" do
      request = CargoDispatchRequest.create!(client: record.master_bl.client, requested_by: create(:user), destination: "Destino")
      request.instructions.create!(criterion: "all", container: record)

      expect { delete container_path(record) }.not_to change(Container, :count)
      expect(response).to redirect_to(container_path(record))
      expect(flash[:alert]).to eq(I18n.t("flash.containers.destroy_restricted"))
      expect(flash[:notice]).to be_nil
    end

    it "lista solo contenedores vigentes por defecto y permite ver los de ciclo cerrado" do
      open_container = create(:container)
      closed = create(:container)
      closed.close_cycle!

      get containers_path
      expect(response.body).to include(open_container.number)
      expect(response.body).not_to include(closed.number)

      get containers_path(cycle: "closed")
      expect(response.body).to include(closed.number)
      expect(response.body).not_to include(open_container.number)

      get containers_path(cycle: "")
      expect(response.body).to include(open_container.number, closed.number)
    end

    it "renders pages without missing translations" do
      [ new_container_path, edit_container_path(record), containers_path, container_path(record) ].each do |path|
        get path
        expect(response.body).not_to include("translation missing", "translation_missing")
      end
    end
  end

  context "as non-admin" do
    before { sign_in create(:user, :cliente) }

    it "cannot create or change the status" do
      expect { post containers_path, params: { container: { number: "MSKU2222222", size: 20, container_type: "standard" } } }.not_to change(Container, :count)
      patch container_path(record), params: { container: { status: "lleno" } }
      expect(record.reload).to be_activo
    end
  end

  it "mantiene el alcance del cliente al consultar fechas históricas" do
    client = create(:client)
    owned = create(:container, client: client, created_at: 1.year.ago)
    other = create(:container, created_at: 1.year.ago)
    sign_in create(:user, :cliente, client: client)

    get containers_path, params: { from_date: "", to_date: "" }

    expect(response.body).to include(container_path(owned))
    expect(response.body).not_to include(container_path(other))
  end

  it "requires login" do
    get containers_path
    expect(response).to redirect_to(new_user_session_path)
  end
end

RSpec.describe "Contenedores como Seguridad", type: :request do
  before { sign_in create(:user, :seguridad) }

  it "ve el navbar, lista, crea, edita y elimina contenedores sin acceder a MBL" do
    container = create(:container, :with_master_bl)

    get containers_path
    expect(response.body).to include(container.number, "Contenedores")
    expect(response.body).not_to include(%(href="/master_bls"))

    get container_path(container)
    expect(response).to have_http_status(:ok)
    expect(response.body).to include(container.master_bl.number)

    post containers_path, params: { container: { number: "ABCD1234567", size: 20, container_type: "standard", category: "imp", status: "lleno", client_id: create(:client).id } }
    expect(Container.find_by(number: "ABCD1234567")).to be_present

    patch container_path(container), params: { container: { size: 40 } }
    expect(container.reload.size).to eq(40)

    expect { delete container_path(container) }.to change(Container, :count).by(-1)
  end

  it "no puede cambiar el estado ni entrar a MBL" do
    container = create(:container, :with_master_bl)
    patch container_path(container), params: { container: { status: "lleno" } }
    expect(container.reload.status).to eq("activo")

    get master_bls_path
    expect(response).not_to have_http_status(:ok)
  end
end
