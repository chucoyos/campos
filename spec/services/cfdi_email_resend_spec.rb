require "rails_helper"

RSpec.describe CfdiEmailResend do
  let(:admin) { create(:user, :admin) }
  let(:customer) { create(:client) }
  let!(:profile) { create(:client_fiscal_profile, client: customer) }
  let(:invoice) do
    record = CfdiInvoice.create!(client: customer, created_by: admin,
                                 receiver_snapshot: profile.attributes.slice("rfc", "legal_name"),
                                 subtotal: 100, tax_amount: 16, total: 116)
    issue = record.operations.create!(kind: :issue, attempt: 1, operation_key: SecureRandom.uuid)
    CfdiIssueLifecycle.claim(issue.id)
    CfdiIssueLifecycle.confirm(issue.id, response: { "esValido" => true, "uuid" => SecureRandom.uuid, "idComprobante" => 123 })
    record.reload
  end
  let(:automatic_email) { invoice.operations.find_by!(kind: :email) }

  before do
    allow(ENV).to receive(:[]).and_call_original
    %w[FACTURADOR_EMAIL_OUTBOX_ENABLED FACTURADOR_EMAIL_ENABLED FACTURADOR_EMAIL_CONTRACT_VALIDATED].each do |name|
      allow(ENV).to receive(:[]).with(name).and_return("true")
    end
  end

  def fail_automatic_email
    profile.update_column(:email, "no-es-email")
    expect(CfdiEmailLifecycle.check_recipient(automatic_email.id)).to eq(:invalid_recipient)
    profile.update!(email: "cliente@example.com")
  end

  it "crea un nuevo envío cuando el anterior falló y lo registra con el administrador" do
    fail_automatic_email
    operation = described_class.call(invoice_id: invoice.id, actor: admin)

    expect(operation).to have_attributes(kind: "email", status: "pending", attempt: 2)
    expect(operation.events.find_by!(kind: "email_resend_requested").actor).to eq(admin)
    expect(automatic_email.reload).to be_status_failed
  end

  it "no permite otro reenvío mientras el envío nuevo sigue pendiente" do
    fail_automatic_email
    described_class.call(invoice_id: invoice.id, actor: admin)

    expect(described_class.resendable?(invoice.reload)).to be(false)
    expect { described_class.call(invoice_id: invoice.id, actor: admin) }
      .to raise_error(described_class::Error, I18n.t("cfdi_invoices.email.resend_not_allowed"))
    expect(invoice.operations.where(kind: :email).count).to eq(2)
  end

  it "rechaza el reenvío mientras el envío automático aún está pendiente" do
    expect(described_class.resendable?(invoice)).to be(false)
    expect { described_class.call(invoice_id: invoice.id, actor: admin) }
      .to raise_error(described_class::Error)
    expect(invoice.operations.where(kind: :email).count).to eq(1)
  end

  it "rechaza a quienes no son administradores" do
    fail_automatic_email
    customer_user = create(:user, role: "cliente")

    expect { described_class.call(invoice_id: invoice.id, actor: customer_user) }
      .to raise_error(described_class::Error)
    expect(invoice.operations.where(kind: :email).count).to eq(1)
  end

  it "permite el reenvío cuando el envío automático quedó incierto" do
    automatic_email.update_column(:status, CfdiInvoiceOperation.statuses[:uncertain])

    expect(described_class.resendable?(invoice.reload)).to be(true)
    expect { described_class.call(invoice_id: invoice.id, actor: admin) }.to change { invoice.operations.where(kind: :email).count }.by(1)
  end

  it "rechaza el reenvío cuando el correo está deshabilitado" do
    fail_automatic_email
    allow(ENV).to receive(:[]).with("FACTURADOR_EMAIL_OUTBOX_ENABLED").and_return("false")

    expect(described_class.resendable?(invoice)).to be(false)
    expect { described_class.call(invoice_id: invoice.id, actor: admin) }.to raise_error(described_class::Error)
  end
end
