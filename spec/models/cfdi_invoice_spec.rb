require "rails_helper"

RSpec.describe CfdiInvoice, type: :model do
  let(:invoice) do
    described_class.create!(client: create(:client), created_by: create(:user, :admin),
                            subtotal: 300, tax_amount: 48, total: 348)
  end

  it { is_expected.to belong_to(:client) }
  it { is_expected.to belong_to(:created_by).class_name("User") }
  it { is_expected.to have_many(:lines).class_name("CfdiInvoiceLine").dependent(:restrict_with_error) }

  it "bloquea un nuevo intento tras una emisión incierta" do
    invoice.claim!
    invoice.mark_uncertain!

    expect(invoice).not_to be_may_retry_rejected
    expect { invoice.retry_rejected! }.to raise_error(AASM::InvalidTransition)
    expect { invoice.confirm_issue! }.to raise_error(AASM::InvalidTransition)
    expect(invoice.reload.status).to eq("uncertain")
  end

  it "exige UUID y confirmación verificada para resolver una emisión incierta" do
    invoice.claim!
    invoice.mark_uncertain!
    invoice.update!(uuid: SecureRandom.uuid)
    expect { invoice.confirm_issue! }.to raise_error(AASM::InvalidTransition)
    invoice.provider_confirmation_verified = true
    invoice.confirm_issue!

    expect(invoice.reload).to be_status_issued
  end

  it "permite volver a encolar únicamente después de un rechazo" do
    invoice.claim!
    invoice.reject!
    invoice.retry_rejected!

    expect(invoice.reload).to be_status_queued
  end

  it "solo permite cancelar una factura emitida y confirma desde cancel_pending" do
    invoice.update!(uuid: SecureRandom.uuid)
    expect { invoice.request_cancellation! }.to raise_error(AASM::InvalidTransition)
    invoice.update_column(:status, "issued")
    invoice.request_cancellation!
    expect(invoice.reload).to be_status_cancel_pending
    invoice.confirm_cancellation!
    expect(invoice.reload).to be_status_cancelled
  end

  it "exige UUID sustituto únicamente para el motivo 01" do
    invoice.update_column(:status, "issued")
    invoice.uuid = SecureRandom.uuid
    invoice.cancellation_motive = "01"
    expect(invoice).not_to be_valid
    invoice.replacement_uuid = SecureRandom.uuid
    expect(invoice).to be_valid
    invoice.cancellation_motive = "02"
    expect(invoice).not_to be_valid
    invoice.replacement_uuid = nil
    expect(invoice).to be_valid
  end

  it "rechaza totales inconsistentes" do
    invoice.total = 347
    expect(invoice).not_to be_valid
  end

  it "rechaza cantidades fraccionarias y subtotales incorrectos" do
    service = ServiceCatalogItem.find_by!(kind: "truck_to_yard")
    line = invoice.lines.build(service_catalog_item: service, service_name: service.name,
                               sat_product_code: service.sat_product_code, sat_unit_code: service.sat_unit_code,
                               tax_object: "02", description: "Maniobra", quantity: 3,
                               unit_price: 100, subtotal: 300, tax_amount: 48, total: 348)
    expect(line).to be_valid
    line.quantity = 1.5
    expect(line).not_to be_valid
    line.quantity = 3
    line.subtotal = 299
    expect(line).not_to be_valid
  end

  it "rechaza IVA para conceptos no objeto de impuesto" do
    service = ServiceCatalogItem.find_by!(kind: "truck_to_yard")
    line = invoice.lines.build(service_catalog_item: service, service_name: service.name,
                               sat_product_code: service.sat_product_code, sat_unit_code: service.sat_unit_code,
                               tax_object: "01", description: "Maniobra", quantity: 1,
                               unit_price: 100, subtotal: 100, tax_amount: 16, total: 116)
    expect(line).not_to be_valid
    expect(line.errors[:tax_amount]).to be_present
    line.tax_amount = 0
    line.total = 100
    expect(line).to be_valid
  end

  it "normaliza la descripción y rechaza una que quede vacía" do
    service = ServiceCatalogItem.find_by!(kind: "truck_to_yard")
    line = invoice.lines.build(service_catalog_item: service, service_name: service.name,
                               sat_product_code: service.sat_product_code, sat_unit_code: service.sat_unit_code,
                               tax_object: "02", description: " Maniobra: camión & grúa \r\n patio ",
                               quantity: 1, unit_price: 100, subtotal: 100, tax_amount: 16, total: 116)
    expect(line.description).to eq("Maniobra: camion grua\npatio")
    line.description = "& %"
    expect(line).not_to be_valid
    expect(line.errors[:description]).to be_present
  end

  it "impide asociar a un evento la operación de otra factura" do
    other = described_class.create!(client: create(:client), created_by: invoice.created_by,
                                    subtotal: 0, tax_amount: 0, total: 0)
    operation = other.operations.create!(kind: :issue, attempt: 1, operation_key: SecureRandom.uuid)
    event = invoice.events.build(kind: "issue", cfdi_invoice_operation: operation)

    expect(event).not_to be_valid
  end

  it "impide modificar o eliminar eventos registrados" do
    event = invoice.events.create!(kind: "issue")
    expect(event.update(kind: "other")).to be(false)
    expect(event.destroy).to be(false)
    expect(event.reload.kind).to eq("issue")
  end

  describe "progreso de emisión" do
    let(:requester) { create(:user, :admin) }

    before { invoice.events.create!(kind: "issue_requested", actor: requester) }

    it "filtra las emisiones en curso solicitadas por el usuario" do
      expect(described_class.issuing_for(requester.id)).to contain_exactly(invoice)
      invoice.claim!
      expect(described_class.issuing_for(requester.id)).to contain_exactly(invoice)
      invoice.mark_uncertain!
      expect(described_class.issuing_for(requester.id)).to be_empty
    end

    it "notifica al solicitante en cada cambio de estado" do
      allow(Turbo::StreamsChannel).to receive(:broadcast_replace_to)
      invoice.claim!
      expect(Turbo::StreamsChannel).to have_received(:broadcast_replace_to)
        .with([ "cfdi_issue", requester.id ], hash_including(target: "cfdi_issue_progress", partial: "cfdi_invoices/issue_progress"))
    end

    it "reemplaza el bloque de estado de la factura al cambiar de estado" do
      allow(Turbo::StreamsChannel).to receive(:broadcast_replace_to)
      invoice.claim!
      expect(Turbo::StreamsChannel).to have_received(:broadcast_replace_to)
        .with("cfdi_invoice", invoice.id, hash_including(target: "cfdi_invoice_status", partial: "cfdi_invoices/live_status"))
    end

    it "no impide el cambio de estado si el broadcast falla" do
      allow(Turbo::StreamsChannel).to receive(:broadcast_replace_to).and_raise(Gem::LoadError, "redis missing")
      expect { invoice.claim! }.not_to raise_error
      expect(invoice.reload).to be_status_processing
    end
  end
end
