require "rails_helper"

RSpec.describe YardServiceChargeGenerator do
  include ActiveSupport::Testing::TimeHelpers

  let(:client) { create(:client) }
  let(:container) { create(:container, client: client) }
  let(:crane_user) { create(:user, :grua) }
  let(:slot) { create(:yard_slot) }

  def place_container
    pass = create(:movement_pass, :standalone, container: container)
    order = create(:work_order, container: container, movement_pass: pass, to_yard_slot: slot)
    CraneTaskService.complete(work_order: order, user: crane_user)
  end

  def exit_container
    pass = create(:movement_pass, :standalone, container: container, movement_type: "salida")
    order = create(:work_order, container: container, movement_pass: pass, movement_type: "salida",
                                from_yard_slot: slot, to_yard_slot: nil)
    CraneTaskService.complete(work_order: order, user: crane_user)
  end

  it "registra el ingreso y calcula almacenaje por fechas locales con la tarifa del cliente al salir" do
    travel_to Time.zone.local(2026, 11, 1, 23) do
      place_container
      expect(container.yard_service_charges.pluck(:kind, :amount)).to eq([ [ "truck_to_yard", 100 ] ])
    end
    storage = ServiceCatalogItem.find_by!(kind: "storage")
    ClientServiceRate.create!(client: client, service_catalog_item: storage, amount: 75, grace_days: 7)
    travel_to Time.zone.local(2026, 11, 8, 1) do
      exit_container
      charge = container.yard_service_charges.find_by!(kind: "storage")
      expect(charge).to have_attributes(storage_total_days: 8, storage_grace_days: 7, quantity: 1, unit_amount: 75, amount: 75)
      storage.update!(amount: 200)
      expect(charge.reload.amount).to eq(75)
      expect(container.yard_service_charges.find_by!(kind: "yard_to_truck").amount).to eq(100)
    end
  end

  it "no crea almacenaje cuando la estancia no supera la gracia" do
    travel_to Time.zone.local(2026, 11, 1, 23) do
      place_container
    end
    travel_to Time.zone.local(2026, 11, 7, 1) do
      exit_container
    end
    expect(container.yard_service_charges.pluck(:kind)).to contain_exactly("truck_to_yard", "yard_to_truck")
  end

  it "aplica el precio especial de una maniobra y conserva su instantánea" do
    service = ServiceCatalogItem.find_by!(kind: "truck_to_yard")
    rate = ClientServiceRate.create!(client: client, service_catalog_item: service, amount: 125)
    place_container
    rate.update!(amount: 150)
    expect(container.yard_service_charges.find_by!(kind: "truck_to_yard")).to have_attributes(
      unit_amount: 125, amount: 125, service_code: service.code, tax_object: "02"
    )
  end

  it "no duplica servicios si se intenta completar dos veces" do
    pass = create(:movement_pass, :standalone, container: container)
    order = create(:work_order, container: container, movement_pass: pass, to_yard_slot: slot)
    CraneTaskService.complete(work_order: order, user: crane_user)
    expect { CraneTaskService.complete(work_order: order, user: crane_user) }.to raise_error(CraneTaskService::Error)
    expect(container.yard_service_charges.count).to eq(1)
  end

  it "revierte la salida si no hay ingreso registrado ni fecha auditada" do
    container.update!(current_yard_slot: slot)
    expect { exit_container }.to raise_error(described_class::Error, I18n.t("yard_service_charges.errors.missing_storage_start"))
    expect(container.reload.current_yard_slot).to eq(slot)
    expect(container.yard_service_charges).to be_empty
    expect(container.movements).to be_empty
  end

  it "usa la fecha auditada para un contenedor existente" do
    container.update!(current_yard_slot: slot)
    override = YardStorageStartOverride.create!(container: container, created_by: create(:user, :admin),
                                                started_on: Time.zone.today - 9, reason: "Registro anterior")
    exit_container
    expect(container.yard_service_charges.find_by!(kind: "storage")).to have_attributes(
      yard_storage_start_override: override, storage_total_days: 10, quantity: 3, amount: 300
    )
  end

  it "revierte el ingreso si el servicio está inactivo" do
    ServiceCatalogItem.find_by!(kind: "truck_to_yard").update!(active: false)
    expect { place_container }.to raise_error(described_class::Error, I18n.t("yard_service_charges.errors.missing_configuration"))
    expect(container.reload.current_yard_slot).to be_nil
    expect(container.movements).to be_empty
    expect(container.yard_service_charges).to be_empty
  end

  it "informa un importe de almacenaje fuera del límite y revierte la salida" do
    travel_to Time.zone.local(2026, 11, 1, 23) do
      place_container
    end
    ServiceCatalogItem.find_by!(kind: "storage").update!(amount: ServiceCatalogItem::MAX_AMOUNT, grace_days: 0)
    travel_to Time.zone.local(2026, 11, 2, 1) do
      expect { exit_container }.to raise_error(described_class::Error, I18n.t("yard_service_charges.errors.amount_exceeded"))
      expect(container.reload.current_yard_slot).to eq(slot)
      expect(container.yard_service_charges.pluck(:kind)).to eq([ "truck_to_yard" ])
    end
  end

  it "genera traspaleo sin almacenaje" do
    pass = create(:movement_pass, :standalone, container: container, movement_type: "traspaleo")
    order = create(:work_order, container: container, movement_pass: pass, movement_type: "traspaleo", to_yard_slot: nil)
    CraneTaskService.complete(work_order: order, user: crane_user)
    expect(container.yard_service_charges.pluck(:kind, :amount)).to eq([ [ "truck_to_truck", 100 ] ])
  end

  it "no cobra movimientos de contenedores con MBL" do
    mbl_container = create(:container, :with_master_bl)
    pass = create(:movement_pass, container_assignment: create(:container_assignment, container: mbl_container))
    order = create(:work_order, container: mbl_container, movement_pass: pass, to_yard_slot: slot)
    CraneTaskService.complete(work_order: order, user: crane_user)
    expect(mbl_container.yard_service_charges).to be_empty
  end
end
