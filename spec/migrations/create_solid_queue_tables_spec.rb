require "active_record"
require_relative "../../db/migrate/20261221203000_create_solid_queue_tables"

RSpec.describe CreateSolidQueueTables do
  let(:connection) { double("connection") }
  let(:migration) { CreateSolidQueueTables.new }

  before { allow(migration).to receive(:connection).and_return(connection) }

  it "prepara la creación cuando no existe ninguna tabla de Solid Queue" do
    allow(connection).to receive(:data_sources).and_return([])
    expect(migration).to receive(:define_queue_schema).with(connection)

    migration.up
  end

  it "rechaza una instalación parcial sin modificarla" do
    allow(connection).to receive(:data_sources).and_return([ "solid_queue_jobs" ])
    expect(migration).not_to receive(:define_queue_schema)

    expect { migration.up }.to raise_error(/instalación incompleta/)
  end

  it "verifica las tablas existentes sin intentar recrearlas" do
    allow(connection).to receive(:data_sources).and_return(described_class::TABLES)
    expect(migration).to receive(:define_queue_schema).with(an_instance_of(described_class::ExistingSchemaVerifier))

    migration.up
  end

  describe described_class::ExistingSchemaVerifier do
    subject(:verifier) { described_class.new(connection) }

    let(:id) { double(name: "id", type: :integer, limit: 8, null: false) }
    let(:name_column) { double(name: "name", type: :string, limit: nil, null: false, default: nil, default_function: nil) }
    let(:index) { double(name: "index_items_on_name", columns: [ "name" ], unique: true, where: nil) }

    before do
      allow(connection).to receive_messages(primary_key: "id", columns: [ id, name_column ],
        indexes: [ index ], supports_datetime_with_precision?: true, valid_column_definition_options: [ :null, :primary_key ])
    end

    def verify_table
      verifier.create_table("items") do |table|
        table.string "name", null: false
        table.index [ "name" ], name: "index_items_on_name", unique: true
      end
    end

    it "acepta columnas e índices compatibles" do
      expect { verify_table }.not_to raise_error
    end

    it "rechaza una columna incompatible" do
      allow(name_column).to receive(:null).and_return(true)

      expect { verify_table }.to raise_error(/columna name/)
    end

    it "rechaza una columna con un límite incompatible" do
      allow(name_column).to receive(:limit).and_return(2)

      expect { verify_table }.to raise_error(/columna name/)
    end

    it "rechaza índices incompatibles" do
      allow(index).to receive(:unique).and_return(false)

      expect { verify_table }.to raise_error(/índice index_items_on_name/)
    end

    it "rechaza una clave foránea ausente" do
      allow(connection).to receive(:foreign_keys).and_return([])

      expect {
        verifier.add_foreign_key("items", "jobs", column: "job_id", on_delete: :cascade)
      }.to raise_error(/clave foránea job_id/)
    end
  end
end
