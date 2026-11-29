require "spec_helper"
require "active_support/all"
require_relative "../../app/services/yard_service_charge_generator"

RSpec.describe YardServiceChargeGenerator do
  let(:client) { double("client") }
  let(:service) { double("service", amount: BigDecimal("100"), grace_days: 7) }
  let(:entry) { double("entry", created_at: Time.zone.local(2026, 11, 1, 23)) }
  let(:entries) { double("entries", where: double(order: double(first: entry))) }
  let(:container) { double("container", movements: entries) }
  let(:movement) { double("movement", container: container, created_at: Time.zone.local(2026, 11, 8, 1)) }
  let(:generator) { described_class.new(movement, double("work order")) }

  around do |example|
    Time.use_zone("America/Mexico_City") { example.run }
  end

  it "cobra un día al cruzar el octavo día calendario" do
    allow(generator).to receive(:configured_service).and_return([ service, nil ])
    expect(generator).to receive(:create_charge).with(client, "storage", quantity: 1, storage: hash_including(
      storage_total_days: 8, storage_grace_days: 7, storage_start_on: Date.new(2026, 11, 1), storage_end_on: Date.new(2026, 11, 8)
    ))
    generator.send(:create_storage_charge, client)
  end

  it "no genera almacenaje si la estadía queda dentro de la gracia" do
    allow(movement).to receive(:created_at).and_return(Time.zone.local(2026, 11, 7, 23))
    allow(generator).to receive(:configured_service).and_return([ service, nil ])
    expect(generator).not_to receive(:create_charge)
    generator.send(:create_storage_charge, client)
  end

  it "aplica días de gracia y precio especiales, incluso cuando la gracia es cero" do
    rate = double("rate", amount: BigDecimal("45"), grace_days: 0)
    allow(generator).to receive(:configured_service).and_return([ service, rate ])
    expect(generator).to receive(:create_charge).with(client, "storage", quantity: 8, storage: hash_including(
      storage_total_days: 8, storage_grace_days: 0
    ))
    generator.send(:create_storage_charge, client)
  end

  it "no genera almacenaje cuando la tarifa diaria es cero" do
    rate = double("rate", amount: BigDecimal("0"), grace_days: 0)
    allow(generator).to receive(:configured_service).and_return([ service, rate ])
    expect(generator).not_to receive(:create_charge)
    generator.send(:create_storage_charge, client)
  end

  it "exige una fecha comprobable cuando no hay ingreso" do
    allow(container).to receive(:movements).and_return(double(where: double(order: double(first: nil))))
    allow(container).to receive(:yard_storage_start_override).and_return(nil)
    allow(generator).to receive(:configured_service).and_return([ service, nil ])
    expect { generator.send(:create_storage_charge, client) }.to raise_error(described_class::Error)
  end

  it "utiliza la fecha de ingreso auditada si no existe un movimiento histórico" do
    override = double("override", started_on: Date.new(2026, 11, 1))
    allow(container).to receive(:movements).and_return(double(where: double(order: double(first: nil))))
    allow(container).to receive(:yard_storage_start_override).and_return(override)
    allow(generator).to receive(:configured_service).and_return([ service, nil ])
    expect(generator).to receive(:create_charge).with(client, "storage", quantity: 1, storage: hash_including(
      yard_storage_start_override: override, storage_entry_movement: nil
    ))
    generator.send(:create_storage_charge, client)
  end

  it "excluye las operaciones de contenedores MBL antes de consultar configuración" do
    allow(container).to receive(:with_master_bl?).and_return(true)
    expect(generator).not_to receive(:configured_service)
    expect(generator.call).to be_nil
  end

  it "excluye el reacomodo de un contenedor bloqueador" do
    target = double("plan", container_id: 2)
    order = double("work order", movement_plan: target, reacomodo?: true)
    allow(container).to receive_messages(with_master_bl?: false, id: 1)
    generator = described_class.new(movement, order)
    expect(generator).not_to receive(:configured_service)
    expect(generator.call).to be_nil
  end
end
