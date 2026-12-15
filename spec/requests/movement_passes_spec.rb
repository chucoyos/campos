require "rails_helper"

RSpec.describe "Pases de movimiento", type: :request do
  let(:carrier) { create(:carrier) }
  let(:client) { create(:client) }
  let(:assignment) { create(:container_assignment, carrier: carrier) }
  let(:vehicle_params) do
    { "0" => { role: "principal", carrier_id: carrier.id, economic_number: "eco-12", operator_name: "Ana López", plate: "xyz-123", unit_type: "full" } }
  end

  it "requiere sesión" do
    get movement_passes_path
    expect(response).to redirect_to(new_user_session_path)
  end

  context "como transporte" do
    before { sign_in create(:user, :transporte, carrier: carrier) }

    it "muestra la descripción y la guía para quien solicita" do
      get movement_passes_path
      expect(response.body).to include(I18n.t("movement_passes.index.description.requester"), I18n.t("movement_passes.guide.requester.intro"))
      expect(response.body).not_to include(I18n.t("movement_passes.guide.internal.intro"))
    end

    it "lista sus asignaciones pendientes para tramitar" do
      assignment
      create(:container_assignment)
      get new_movement_pass_path
      expect(response.body).to include(assignment.container.number)
    end

    it "muestra el formulario con la empresa precargada" do
      get new_movement_pass_path(assignment_id: assignment.id)
      expect(response.body).to include(carrier.name, "movement_pass[vehicles_attributes][0][operator_name]")
      doc = Nokogiri::HTML(response.body)
      unit_types = doc.css('select[name*="[unit_type]"] option').reject { |option| option["value"].blank? }
      expect(unit_types.map { |option| option["value"] }).to eq(%w[sencillo full patona_plana_2_ejes])
      expect(unit_types.map(&:text)).to eq([ "Sencillo", "Full", "Patona o plana de 2 ejes" ])
    end

    it "emite pases con unidad patona o plana de 2 ejes" do
      attributes = vehicle_params.deep_dup
      attributes["0"][:unit_type] = "patona_plana_2_ejes"

      post movement_passes_path, params: {
        assignment_id: assignment.id,
        movement_pass: { vehicles_attributes: attributes }
      }

      expect(response).to redirect_to(movement_pass_path(MovementPass.last))
      expect(MovementPass.last.vehicle("principal").unit_type).to eq("patona_plana_2_ejes")
    end

    it "emite el pase con vehículo y muestra el QR" do
      expect {
        post movement_passes_path, params: { assignment_id: assignment.id, movement_pass: { vehicles_attributes: vehicle_params } }
      }.to change(MovementPass, :count).by(1)

      pass = MovementPass.last
      expect(response).to redirect_to(movement_pass_path(pass))
      expect(pass).to have_attributes(movement_type: "ingreso", carrier: carrier, requested_by: User.last)
      expect(pass.vehicle("principal")).to have_attributes(operator_name: "Ana López", plate: "XYZ123", unit_type: "full")

      expect(RQRCode::QRCode).to receive(:new).with(a_string_matching(%r{\Ahttps?://[^/]+#{Regexp.escape(gate_pass_path(pass.token))}\z}), level: :m).and_call_original
      follow_redirect!
      expect(response.body).to include(pass.token, "data:image/svg+xml;base64")
    end

    it "descarga el PDF del pase vigente" do
      pass = create(:movement_pass, container_assignment: assignment)
      expect(RQRCode::QRCode).to receive(:new).with(a_string_matching(%r{\Ahttps?://[^/]+#{Regexp.escape(gate_pass_path(pass.token))}\z}), level: :m).and_call_original

      get movement_pass_path(pass, format: :pdf)

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("application/pdf")
      expect(response.body).to start_with("%PDF")
      expect(pdf_text(response.body)).to include("Pase de movimiento", "Recepción de Contenedor", "Datos del movimiento", "Vehículo", "Operador")
    end

    it "distingue recepción y entrega en los PDF de resguardo y MBL, sin cambiar traspaleo" do
      [
        [ create(:movement_pass, :standalone), "Recepción de Contenedor" ],
        [ create(:movement_pass, :standalone, movement_type: "salida"), "Entrega de Contenedor" ],
        [ create(:movement_pass, container_assignment: create(:container_assignment, carrier: carrier, operation: "ingreso")), "Recepción de Contenedor" ],
        [ create(:movement_pass, container_assignment: create(:container_assignment, carrier: carrier, operation: "salida")), "Entrega de Contenedor" ],
        [ create(:movement_pass, :standalone, movement_type: "traspaleo"), "TRASPALEO" ]
      ].each do |pass, subtitle|
        pdf = MovementPassPdf.new(pass, gate_url: "https://example.test/gate/test").render
        expect(pdf_text(pdf)).to include("Pase de movimiento", subtitle)
      end
    end

    it "no descarga un PDF vencido" do
      pass = create(:movement_pass, container_assignment: assignment)
      pass.update_columns(expires_at: 1.minute.ago)
      get movement_pass_path(pass, format: :pdf)
      expect(response).to redirect_to(movement_pass_path(pass))
      expect(pass.reload).to be_vencido
    end

    it "permite emitir un pase nuevo tras cancelar o vencer el anterior" do
      pass = create(:movement_pass, container_assignment: assignment)
      pass.cancelar!
      get new_movement_pass_path
      expect(response.body).to include(assignment.container.number)
      expect {
        post movement_passes_path, params: { assignment_id: assignment.id, movement_pass: { vehicles_attributes: vehicle_params } }
      }.to change(MovementPass, :count).by(1)

      MovementPass.last.update_columns(expires_at: 1.minute.ago)
      get new_movement_pass_path
      expect(response.body).to include(assignment.container.number)
      expect {
        post movement_passes_path, params: { assignment_id: assignment.id, movement_pass: { vehicles_attributes: vehicle_params } }
      }.to change(MovementPass, :count).by(1)
    end

    it "oculta la asignación mientras tenga un pase activo" do
      create(:movement_pass, container_assignment: assignment)
      get new_movement_pass_path
      expect(response.body).not_to include(assignment.container.number)
    end

    it "rechaza datos incompletos del vehículo" do
      expect {
        post movement_passes_path, params: { assignment_id: assignment.id, movement_pass: { vehicles_attributes: { "0" => { role: "principal", operator_name: "" } } } }
      }.not_to change(MovementPass, :count)
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "no tramita asignaciones de otro transportista" do
      other = create(:container_assignment)
      expect {
        post movement_passes_path, params: { assignment_id: other.id, movement_pass: { vehicles_attributes: vehicle_params } }
      }.not_to change(MovementPass, :count)
    end

    it "no ve pases ajenos" do
      other = create(:movement_pass)
      get movement_pass_path(other)
      expect(response).to redirect_to(root_path)
    end

    it "cancela su pase vigente" do
      pass = create(:movement_pass, container_assignment: assignment)
      patch cancel_movement_pass_path(pass)
      expect(pass.reload).to be_cancelado
    end

    it "filtra el listado por movimiento" do
      pass = create(:movement_pass, container_assignment: assignment)
      get movement_passes_path(movement_type: "salida")
      expect(response.body).not_to include(pass.container.number)
    end

    private

    def pdf_text(pdf)
      pdf.scan(/<([0-9a-f]+)>/i).flatten.map do |hex|
        bytes = [ hex ].pack("H*")
        if bytes.start_with?("\xFE\xFF".b)
          bytes.byteslice(2..).force_encoding("UTF-16BE").encode("UTF-8")
        else
          bytes.force_encoding("Windows-1252").encode("UTF-8")
        end
      end.join
    end
  end

  it "fuerza el transportista del usuario aunque se envíe otro" do
    sign_in create(:user, :transporte, carrier: carrier)
    post movement_passes_path, params: { assignment_id: assignment.id,
                                         movement_pass: { vehicles_attributes: { "0" => vehicle_params["0"].merge(carrier_id: create(:carrier).id) } } }
    expect(MovementPass.last.vehicle("principal")).to have_attributes(carrier: carrier, economic_number: "ECO-12")
  end

  context "como cliente con contenedor de resguardo" do
    let(:container) { create(:container, client: client) }

    before { sign_in create(:user, :cliente, client: client, carrier: carrier) }

    it "preselecciona el estado actual del contenedor en los pases de resguardo" do
      %w[lleno vacio].each do |status|
        container.update!(status: status)
        %w[ingreso salida traspaleo].each do |movement_type|
          get new_movement_pass_path(container_id: container.id, movement_type: movement_type)
          page = Nokogiri::HTML(response.body)
          selected = page.at_css('select[name="movement_pass[load_status]"] option[selected]')
          expect(selected["value"]).to eq(status)
        end
      end
    end

    it "conserva el estado elegido al corregir errores del pase" do
      post movement_passes_path, params: { container_id: container.id, movement_type: "ingreso",
                                          movement_pass: { load_status: "vacio", vehicles_attributes: { "0" => { role: "principal" } } } }
      expect(response).to have_http_status(:unprocessable_content)
      selected = Nokogiri::HTML(response.body).at_css('select[name="movement_pass[load_status]"] option[selected]')
      expect(selected["value"]).to eq("vacio")
    end

    it "conserva el estado sin especificar al corregir una salida" do
      post movement_passes_path, params: { container_id: container.id, movement_type: "salida",
                                          movement_pass: { load_status: "", vehicles_attributes: { "0" => { role: "principal" } } } }
      expect(response).to have_http_status(:unprocessable_content)
      options = Nokogiri::HTML(response.body).css('select[name="movement_pass[load_status]"] option')
      selected = options.find { |option| option["selected"] } || options.first
      expect(selected["value"]).to eq("")
    end

    it "remite al detalle para solicitar pases de resguardo y no lista contenedores" do
      kept = container
      closed = create(:container, client: client)
      closed.close_cycle!

      get new_movement_pass_path
      expect(response.body).not_to include(kept.number, closed.number)
      expect(response.body).to include(I18n.t("movement_passes.new.standalone_hint"), containers_path)

      get container_path(kept)
      %w[ingreso traspaleo].each do |type|
        link = Nokogiri::HTML(response.body).at_css("a[href='#{new_movement_pass_path(container_id: kept.id, movement_type: type)}']")
        expect(link).to be_present
      end
      expect(Nokogiri::HTML(response.body).at_css("a[href='#{new_movement_pass_path(container_id: kept.id, movement_type: 'salida')}']")).to be_nil

      kept.update!(current_yard_slot: create(:yard_slot))
      get container_path(kept)
      page = Nokogiri::HTML(response.body)
      %w[salida traspaleo].each do |type|
        expect(page.at_css("a[href='#{new_movement_pass_path(container_id: kept.id, movement_type: type)}']")).to be_present
      end
      expect(page.at_css("a[href='#{new_movement_pass_path(container_id: kept.id, movement_type: 'ingreso')}']")).to be_nil

      get container_path(closed)
      expect(response.body).not_to include(I18n.t("containers.show.movement_passes_hint"))

      expect {
        post movement_passes_path, params: { container_id: closed.id, movement_type: "ingreso",
                                             movement_pass: { load_status: "vacio", vehicles_attributes: vehicle_params } }
      }.not_to change(MovementPass, :count)
    end

    it "solicita ingreso declarando el estado de carga" do
      get new_movement_pass_path(container_id: container.id, movement_type: "ingreso")
      page = Nokogiri::HTML(response.body)
      back = page.css("a").find { |link| link.text.include?(I18n.t("movement_passes.new.back_to_container")) }
      expect(back["href"]).to eq(container_path(container))
      cancel = page.css("a").find { |link| link.text.include?(I18n.t("shared.actions.cancel")) }
      expect(cancel["href"]).to eq(container_path(container))

      expect {
        post movement_passes_path, params: { container_id: container.id, movement_type: "ingreso",
                                             movement_pass: { load_status: "vacio", vehicles_attributes: vehicle_params } }
      }.to change(MovementPass, :count).by(1)
      expect(MovementPass.last).to have_attributes(load_status: "vacio", client: client)
    end

    it "solicita traspaleo con dos vehículos" do
      get new_movement_pass_path(container_id: container.id, movement_type: "traspaleo")
      expect(response.body).to include("vehicles_attributes][1]")

      vehicles = vehicle_params.merge("1" => { role: "destino", carrier_id: carrier.id, operator_name: "Luis", plate: "DEF456", unit_type: "sencillo" })
      expect {
        post movement_passes_path, params: { container_id: container.id, movement_type: "traspaleo", movement_pass: { vehicles_attributes: vehicles } }
      }.to change(MovementPass, :count).by(1)
      expect(MovementPass.last.vehicles.count).to eq(2)
    end

    it "no tramita contenedores de otro cliente ni con MBL" do
      foreign = create(:container)
      with_bl = create(:container, :with_master_bl)
      [ foreign, with_bl ].each do |item|
        expect {
          post movement_passes_path, params: { container_id: item.id, movement_type: "salida", movement_pass: { vehicles_attributes: vehicle_params } }
        }.not_to change(MovementPass, :count)
      end
    end

    it "no inventa traspaleo en el flujo MBL" do
      sign_in create(:user, :cliente, client: client, carrier: create(:carrier))
      expect {
        post movement_passes_path, params: { assignment_id: assignment.id, movement_pass: { vehicles_attributes: vehicle_params } }
      }.not_to change(MovementPass, :count)
    end
  end

  context "como cliente sin transportista vinculado" do
    it "no puede solicitar pases" do
      sign_in create(:user, :cliente, client: client)
      get new_movement_pass_path
      expect(response).to redirect_to(movement_passes_path)
      expect(flash[:alert]).to eq(I18n.t("movement_passes.new.carrier_required"))
    end

    it "regresa al contenedor con un aviso si intenta solicitar un pase" do
      owner = create(:client)
      sign_in create(:user, :cliente, client: owner)
      container = create(:container, client: owner)
      get new_movement_pass_path(container_id: container.id, movement_type: "ingreso")
      expect(response).to redirect_to(container_path(container))
      expect(flash[:alert]).to eq(I18n.t("movement_passes.new.carrier_required"))
    end
  end

  context "como admin" do
    before { sign_in create(:user, :admin) }

    it "elige libremente el transportista" do
      other = create(:carrier)
      post movement_passes_path, params: { assignment_id: assignment.id,
                                           movement_pass: { vehicles_attributes: { "0" => vehicle_params["0"].merge(carrier_id: other.id) } } }
      expect(MovementPass.last.vehicle("principal").carrier).to eq(other)
    end

    it "ofrece los pases en el detalle del contenedor de resguardo, no en uno con MBL" do
      standalone = create(:container)
      get container_path(standalone)
      expect(response.body).to include(I18n.t("containers.show.movement_passes_hint"))
      get container_path(assignment.container)
      expect(response.body).not_to include(I18n.t("containers.show.movement_passes_hint"))
    end
  end

  context "como Seguridad" do
    before { sign_in create(:user, :seguridad) }

    it "muestra la descripción y la guía interna" do
      get movement_passes_path
      expect(response.body).to include(I18n.t("movement_passes.index.description.internal"), I18n.t("movement_passes.guide.internal.intro"))
      expect(response.body).not_to include(I18n.t("movement_passes.guide.requester.intro"))
    end

    it "consulta pases pero no puede emitirlos" do
      pass = create(:movement_pass)
      get movement_passes_path
      expect(response.body).to include(pass.container.number)
      movement_type = Nokogiri::HTML(response.body).at_css("[data-movement-type='ingreso']")
      expect(movement_type.text).to include(I18n.t("movement_passes.types.ingreso"))
      expect(movement_type["class"]).to include("font-bold", "bg-emerald-100")

      get new_movement_pass_path
      expect(response).to redirect_to(root_path)
    end

    it "no ofrece solicitar pases en el detalle del contenedor" do
      get container_path(create(:container))
      expect(response.body).not_to include(I18n.t("containers.show.movement_passes_hint"))
    end
  end
end
