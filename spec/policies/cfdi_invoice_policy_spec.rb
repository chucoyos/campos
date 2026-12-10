require "rails_helper"

RSpec.describe CfdiInvoicePolicy do
  let(:client) { create(:client) }
  let(:other_client) { create(:client) }
  let(:admin) { create(:user, :admin) }
  let(:customer) { create(:user, :cliente, client: client) }
  let!(:invoice) { CfdiInvoice.create!(client: client, created_by: admin, subtotal: 0, tax_amount: 0, total: 0) }
  let!(:other_invoice) { CfdiInvoice.create!(client: other_client, created_by: admin, subtotal: 0, tax_amount: 0, total: 0) }

  it "restringe la consulta a facturas del cliente titular" do
    expect(described_class.new(customer, invoice).show?).to be_truthy
    expect(described_class.new(customer, other_invoice).show?).to be_falsey
    expect(described_class::Scope.new(customer, CfdiInvoice).resolve).to contain_exactly(invoice)
  end

  it "permite editar a administración solo antes del reclamo" do
    policy = described_class.new(admin, invoice)
    expect(policy.update?).to be_truthy
    invoice.claim!
    expect(policy.update?).to be_falsey
    expect(policy.destroy?).to be_falsey
    invoice.reject!
    expect(policy.update?).to be_falsey
    expect(policy.destroy?).to be_falsey
    expect(described_class.new(customer, invoice).update?).to be_falsey
  end

  it "reserva la sincronización identificada a administración" do
    invoice.claim!
    invoice.mark_uncertain!
    invoice.update!(uuid: SecureRandom.uuid)
    expect(described_class.new(admin, invoice).sync_documents?).to be_falsey
    invoice.update!(provider_confirmation_verified: true)
    invoice.confirm_issue!
    expect(described_class.new(admin, invoice).sync_documents?).to be_truthy
    expect(described_class.new(customer, invoice).sync_documents?).to be_falsey
  end

  it "reserva la solicitud de reintento de correo a administración para facturas emitidas" do
    expect(described_class.new(admin, invoice).retry_email?).to be_falsey
    issue = invoice.operations.create!(kind: :issue, attempt: 1, operation_key: SecureRandom.uuid)
    CfdiIssueLifecycle.claim(issue.id)
    CfdiIssueLifecycle.confirm(issue.id, response: { "esValido" => true, "uuid" => SecureRandom.uuid, "idComprobante" => 123 })
    invoice.reload
    expect(described_class.new(admin, invoice).retry_email?).to be_truthy
    expect(described_class.new(customer, invoice).retry_email?).to be_falsey
  end

  it "reserva el reenvío manual de correo a administración solo para facturas emitidas con UUID" do
    expect(described_class.new(admin, invoice).resend_email?).to be_falsey
    issue = invoice.operations.create!(kind: :issue, attempt: 1, operation_key: SecureRandom.uuid)
    CfdiIssueLifecycle.claim(issue.id)
    CfdiIssueLifecycle.confirm(issue.id, response: { "esValido" => true, "uuid" => SecureRandom.uuid, "idComprobante" => 123 })
    invoice.reload
    expect(described_class.new(admin, invoice).resend_email?).to be_truthy
    expect(described_class.new(customer, invoice).resend_email?).to be_falsey
  end

  it "reserva la solicitud de emisión a administración con proformas pendientes" do
    expect(described_class.new(admin, invoice).request_issue?).to be_truthy
    expect(described_class.new(customer, invoice).request_issue?).to be_falsey
    invoice.claim!
    expect(described_class.new(admin, invoice).request_issue?).to be_falsey
  end

  it "permite reintentar solo a administración con factura rechazada" do
    expect(described_class.new(admin, invoice).retry_issue?).to be_falsey
    invoice.update_columns(status: "rejected")
    expect(described_class.new(admin, invoice).retry_issue?).to be_truthy
    expect(described_class.new(customer, invoice).retry_issue?).to be_falsey
  end

  it "reserva la cancelación y su conciliación a administración" do
    invoice.update!(uuid: SecureRandom.uuid)
    invoice.update_column(:status, "issued")
    expect(described_class.new(admin, invoice).request_cancel?).to be_truthy
    expect(described_class.new(customer, invoice).request_cancel?).to be_falsey
    invoice.request_cancellation!
    expect(described_class.new(admin, invoice).reconcile_cancel?).to be_truthy
    expect(described_class.new(customer, invoice).reconcile_cancel?).to be_falsey
  end
end
