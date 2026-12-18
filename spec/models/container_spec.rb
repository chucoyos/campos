require "rails_helper"

RSpec.describe Container, type: :model do
  subject { build(:container) }

  it { is_expected.to belong_to(:master_bl).optional }
  it { is_expected.to validate_presence_of(:number) }
  it { is_expected.to validate_inclusion_of(:size).in_array([ 20, 40 ]) }
  it { is_expected.to define_enum_for(:container_type).with_values(standard: "standard", hq: "hq", fr: "fr", rz: "rz", ot: "ot", tk: "tk").backed_by_column_of_type(:string) }
  it { is_expected.to define_enum_for(:category).with_values(imp: "imp", exp: "exp", not_applicable: "n/a", empty: "empty").backed_by_column_of_type(:string) }

  describe "category" do
    it "is required for new containers" do
      container = build(:container, category: nil)

      expect(container).not_to be_valid
      expect(container.errors[:category]).to be_present
    end

    it "allows existing legacy containers to remain without a category when updated for another field" do
      container = create(:container)
      Container.where(id: container.id).update_all(category: nil)
      container.reload

      expect(container.update(size: 40)).to be(true)
      expect(container.reload.category).to be_nil
    end

    it "does not allow a category to be removed once assigned" do
      container = create(:container, category: "exp")

      expect(container.update(category: nil)).to be(false)
      expect(container.errors[:category]).to be_present
    end
  end

  describe "number" do
    it "rechaza un número ya usado por un contenedor vigente, sin importar mayúsculas" do
      create(:container, number: "MSKU1234567")

      duplicate = build(:container, number: "msku1234567")
      expect(duplicate).not_to be_valid
      expect(duplicate.errors[:number]).to include(I18n.t("activerecord.errors.models.container.attributes.number.taken_active"))
    end

    it "permite reutilizar el número cuando el ciclo anterior ya terminó" do
      create(:container, number: "MSKU1234567").close_cycle!

      expect(build(:container, number: "MSKU1234567")).to be_valid
    end

    it "garantiza la unicidad vigente en la base de datos y reporta la carrera como error de validación" do
      create(:container, number: "MSKU1234567")
      duplicate = build(:container, number: "MSKU1234567")

      expect(duplicate.save(validate: false)).to be(false)
      expect(duplicate.errors[:number]).to be_present
    end

    it "cierra el ciclo sin disparar validaciones ni cambiar el estado" do
      container = create(:container)

      expect { container.close_cycle! }.to change(container, :closed?).from(false).to(true)
      expect(Container.active).not_to include(container)
    end

    it "normalizes spaces, hyphens and case" do
      expect(build(:container, number: " msku 123456-7 ").number).to eq("MSKU1234567")
    end

    it "accepts 4 letters followed by 7 digits" do
      expect(build(:container, number: "MSKU1234567")).to be_valid
    end

    %w[MSK1234567 MSKU123456 MSKU12345678 1234MSKU567 MSKU12345A7].each do |invalid|
      it "rejects #{invalid}" do
        expect(build(:container, number: invalid)).not_to be_valid
      end
    end
  end

  describe "without MBL" do
    %w[lleno vacio].each do |status|
      it "can be created as #{status}" do
        expect(build(:container, status: status)).to be_valid
      end
    end

    %w[activo entregado].each do |status|
      it "cannot be #{status}" do
        expect(build(:container, status: status)).not_to be_valid
      end
    end

    it "has no available transitions" do
      container = create(:container, status: "lleno")
      expect(container.may_vaciar?).to be(false)
      expect { container.vaciar! }.to raise_error(AASM::InvalidTransition)
    end

    it "cannot be given an MBL later" do
      container = create(:container)
      expect(container.update(master_bl: create(:master_bl))).to be(false)
    end
  end

  describe "with MBL" do
    it "always starts as activo" do
      expect(create(:container, master_bl: create(:master_bl), status: "vacio")).to be_activo
    end

    it "follows activo -> lleno -> vacio -> entregado" do
      container = create(:container, :with_master_bl)
      container.llenar!
      expect(container).to be_lleno
      container.vaciar!
      expect(container).to be_vacio
      container.entregar!
      expect(container).to be_entregado
    end

    it "cannot skip steps" do
      container = create(:container, :with_master_bl)
      expect(container.may_vaciar?).to be(false)
      expect { container.vaciar! }.to raise_error(AASM::InvalidTransition)
      expect { container.entregar! }.to raise_error(AASM::InvalidTransition)
      expect(container.reload).to be_activo
    end

    it "does not leave entregado" do
      container = create(:container, :with_master_bl)
      container.llenar!
      container.vaciar!
      container.entregar!
      expect([ container.may_llenar?, container.may_vaciar?, container.may_entregar? ]).to all(be(false))
    end

    it "cannot lose its MBL" do
      container = create(:container, :with_master_bl)
      expect(container.update(master_bl: nil)).to be(false)
    end
  end
end
