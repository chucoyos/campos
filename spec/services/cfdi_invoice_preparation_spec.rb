require "rails_helper"

RSpec.describe CfdiInvoicePreparation do
  let(:admin) { create(:user, :admin) }
  let(:client) { create(:client) }
  let!(:profile) { create(:client_fiscal_profile, client: client) }
  let(:taxed) { ServiceCatalogItem.find_by!(kind: "truck_to_yard") }
  let(:untaxed) { ServiceCatalogItem.find_by!(kind: "yard_to_truck").tap { |item| item.update!(tax_object: "01") } }
  let(:lines) do
    [
      { service_catalog_item_id: taxed.id, description: "Maniobra camión", quantity: "3", unit_price: "100.00" },
      { service_catalog_item_id: untaxed.id, description: "Otro servicio", quantity: "1", unit_price: "20.00" }
    ]
  end

  def prepare
    described_class.call(actor: admin, client_id: client.id, lines: lines)
  end

  it "guarda conceptos, instantánea fiscal y operación pendiente en una transacción" do
    invoice = prepare
    expect(invoice.reload).to have_attributes(client: client, subtotal: 320, tax_amount: 48, total: 368)
    expect(invoice.receiver_snapshot).to include("rfc" => profile.rfc, "legal_name" => profile.legal_name)
    expect(invoice.receiver_snapshot).not_to have_key("email")
    expect(invoice.lines.order(:id).map(&:tax_amount)).to eq([ 48, 0 ])
    expect(invoice.operations.sole).to have_attributes(kind: "issue", status: "pending", attempt: 1)

    taxed.update!(name: "Nombre nuevo", amount: 150)
    profile.update!(legal_name: "Nombre nuevo")
    expect(invoice.reload.lines.order(:id).first).to have_attributes(service_name: "Camión-piso", unit_price: 100)
    expect(invoice.receiver_snapshot["legal_name"]).not_to eq("Nombre nuevo")
  end

  it "no bloquea la preparación cuando el correo fiscal es inválido" do
    profile.update_column(:email, "correo-invalido")
    expect(prepare.operations.sole).to be_status_pending
  end

  it "revierte todo si hay un servicio inactivo" do
    untaxed.update!(active: false)
    expect { prepare }.to raise_error(described_class::Error, I18n.t("cfdi_invoices.preparation.invalid_service"))
    expect(CfdiInvoice.count).to eq(0)
    expect(CfdiInvoiceOperation.count).to eq(0)
  end

  it "rechaza cantidades inválidas sin guardar la factura" do
    lines.first[:quantity] = "1.5"
    expect { prepare }.to raise_error(ArgumentError)
    expect(CfdiInvoice.count).to eq(0)
  end

  it "rechaza descripciones que quedan vacías al normalizar" do
    lines.first[:description] = "& %"
    expect { prepare }.to raise_error(ActiveRecord::RecordInvalid)
    expect(CfdiInvoice.count).to eq(0)
  end

  it "revierte la factura y conceptos si falla el registro de la operación" do
    allow(SecureRandom).to receive(:uuid).and_return("7a663b0c-50c5-4765-a8eb-fcce47091062")
    prepare
    expect { prepare }.to raise_error(ActiveRecord::RecordInvalid)
    expect(CfdiInvoice.count).to eq(1)
    expect(CfdiInvoiceLine.count).to eq(2)
    expect(CfdiInvoiceOperation.count).to eq(1)
  end

  it "requiere perfil fiscal y usuario administrador" do
    client.client_fiscal_profile.destroy!
    expect { prepare }.to raise_error(described_class::Error, I18n.t("cfdi_invoices.preparation.invalid_profile"))
    expect {
      described_class.call(actor: create(:user, :cliente, client: client), client_id: client.id, lines: lines)
    }.to raise_error(described_class::Error, I18n.t("cfdi_invoices.preparation.unauthorized"))
  end

  it "actualiza una proforma pendiente y guarda una instantánea inmutable de la versión anterior" do
    invoice = prepare
    operation = invoice.operations.sole
    version = invoice.lock_version
    lines.first[:description] = "Maniobra corregida"
    described_class.update(actor: admin, invoice_id: invoice.id, lock_version: version, client_id: client.id, lines: lines)

    expect(invoice.reload.lock_version).to be > version
    expect(invoice.lines.order(:id).first.description).to eq("Maniobra corregida")
    expect(invoice.operations.sole).to have_attributes(id: operation.id, status: "pending")
    event = invoice.events.sole
    expect(event).to have_attributes(kind: "proforma_updated", actor: admin)
    expect(event.details.fetch("previous")).to include("client_id" => client.id, "total" => "368.0")
    expect(event.details.dig("previous", "lines").first).to include("description" => "Maniobra camion", "tax_object" => "02")
    expect {
      described_class.update(actor: admin, invoice_id: invoice.id, lock_version: version, client_id: client.id, lines: lines)
    }.to raise_error(described_class::Error, I18n.t("cfdi_invoices.preparation.stale"))
  end

  it "revierte los cambios y conserva los conceptos anteriores cuando los datos nuevos son inválidos" do
    invoice = prepare
    lines.first[:description] = "& %"
    expect {
      described_class.update(actor: admin, invoice_id: invoice.id, lock_version: invoice.lock_version,
                             client_id: client.id, lines: lines)
    }.to raise_error(ActiveRecord::RecordInvalid)
    expect(invoice.reload.lines.order(:id).first.description).to eq("Maniobra camion")
    expect(invoice.events).to be_empty
  end

  it "revierte la sustitución de líneas si no se puede guardar el evento de auditoría" do
    invoice = prepare
    lines.first[:description] = "Corregida"
    allow_any_instance_of(CfdiInvoiceEvent).to receive(:valid?).and_return(false)
    expect {
      described_class.update(actor: admin, invoice_id: invoice.id, lock_version: invoice.lock_version,
                             client_id: client.id, lines: lines)
    }.to raise_error(ActiveRecord::RecordInvalid)
    expect(invoice.reload.lines.order(:id).first.description).to eq("Maniobra camion")
    expect(invoice.events).to be_empty
  end

  it "conserva el receptor anterior en el evento al cambiar de cliente" do
    invoice = prepare
    other = create(:client)
    other_profile = create(:client_fiscal_profile, client: other, rfc: "EKU9003173C9")
    described_class.update(actor: admin, invoice_id: invoice.id, lock_version: invoice.lock_version,
                           client_id: other.id, lines: lines)
    expect(invoice.reload).to have_attributes(client: other, created_by: admin)
    expect(invoice.receiver_snapshot["rfc"]).to eq(other_profile.rfc)
    expect(invoice.events.sole.details.dig("previous", "receiver", "rfc")).to eq(profile.rfc)
  end

  it "impide la edición después del reclamo y a usuarios no autorizados" do
    invoice = prepare
    version = invoice.lock_version
    expect {
      described_class.update(actor: create(:user, :cliente, client: client), invoice_id: invoice.id,
                             lock_version: version, client_id: client.id, lines: lines)
    }.to raise_error(described_class::Error, I18n.t("cfdi_invoices.preparation.unauthorized"))
    CfdiIssueLifecycle.claim(invoice.operations.sole.id)
    expect {
      described_class.update(actor: admin, invoice_id: invoice.id, lock_version: version, client_id: client.id, lines: lines)
    }.to raise_error(described_class::Error, I18n.t("cfdi_invoices.preparation.not_editable"))
    expect(invoice.reload.lines.order(:id).first.description).to eq("Maniobra camion")
  end

  it "no modifica operaciones pendientes que ya tienen evidencia de envío" do
    invoice = prepare
    invoice.operations.sole.update!(request_snapshot: { "version" => "4.0" })
    expect {
      described_class.update(actor: admin, invoice_id: invoice.id, lock_version: invoice.lock_version,
                             client_id: client.id, lines: lines)
    }.to raise_error(described_class::Error, I18n.t("cfdi_invoices.preparation.not_editable"))
  end

  it "impide editar después de solicitar la emisión, incluso antes del reclamo" do
    invoice = prepare
    issuer = { "rfc" => "TEST", "legal_name" => "Emisor", "tax_regime_code" => "612", "postal_code" => "77500" }
    allow(CfdiIssueOutbox).to receive(:enabled?).and_return(true)
    allow(CfdiIssueOutbox).to receive(:configured_issuer).and_return(issuer)
    CfdiIssueOutbox.request(operation_id: invoice.operations.sole.id, actor: admin,
                            lock_version: invoice.lock_version, issuer: issuer)
    expect {
      described_class.update(actor: admin, invoice_id: invoice.id, lock_version: invoice.reload.lock_version,
                             client_id: client.id, lines: lines)
    }.to raise_error(described_class::NotEditable)
    expect(invoice.lines.order(:id).first.description).to eq("Maniobra camion")
  end
end
