require "spec_helper"
require "active_support/core_ext/object/blank"
require_relative "../../app/policies/application_policy"
require_relative "../../app/policies/yard_service_charge_policy"

RSpec.describe YardServiceChargePolicy do
  let(:record) { double("service", client_id: 7) }

  it "permite al cliente titular consultar sus servicios, pero no los de otro cliente" do
    user = double("client", admin?: false, cliente?: true, client_id: 7)
    expect(described_class.new(user, record).show?).to be(true)
    expect(described_class.new(user, double(client_id: 8)).show?).to be(false)

    scope = double("charges")
    expect(scope).to receive(:where).with(client_id: 7).and_return(:own_charges)
    expect(described_class::Scope.new(user, scope).resolve).to eq(:own_charges)
  end

  it "permite a administración consultar todos los servicios" do
    user = double("admin", admin?: true)
    scope = double("charges")
    expect(scope).to receive(:all).and_return(:all_charges)
    expect(described_class.new(user, record).show?).to be(true)
    expect(described_class::Scope.new(user, scope).resolve).to eq(:all_charges)
  end

  it "niega el acceso a otros roles y a clientes sin entidad vinculada" do
    [ double("operator", admin?: false, cliente?: false),
      double("unlinked", admin?: false, cliente?: true, client_id: nil) ].each do |user|
      expect(described_class.new(user, record).index?).to be_falsey
      scope = double("charges")
      expect(scope).to receive(:none).and_return(:no_charges)
      expect(described_class::Scope.new(user, scope).resolve).to eq(:no_charges)
    end
  end
end
