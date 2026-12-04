require "rails_helper"
require "timeout"

RSpec.describe "Reclamo concurrente de correo CFDI" do
  self.use_transactional_tests = false

  it "serializa la reserva, el preflight y el reclamo entre procesos" do
    customer = profile = admin = invoice = nil
    threads = []
    begin
      customer = create(:client, name: "Prueba correo #{SecureRandom.hex(12)}")
      profile = create(:client_fiscal_profile, client: customer)
      admin = create(:user, :admin)
      invoice = CfdiInvoice.create!(client: customer, created_by: admin,
                                    receiver_snapshot: profile.attributes.slice("rfc", "legal_name"),
                                    subtotal: 100, tax_amount: 16, total: 116)
      issue = invoice.operations.create!(kind: :issue, attempt: 1, operation_key: SecureRandom.uuid)
      CfdiIssueLifecycle.claim(issue.id)
      CfdiIssueLifecycle.confirm(issue.id, response: { "esValido" => true, "uuid" => SecureRandom.uuid, "idComprobante" => 123 })
      invoice.reload
      operation = invoice.operations.find_by!(kind: :email)
      summary = { "uuid" => invoice.uuid, "idResumenComprobante" => 99, "fecha" => "2026-01-02T12:00:00",
                  "total" => BigDecimal("116"), "receptorRfc" => profile.rfc, "satTipoDeComprobante" => "I" }
      concurrent = lambda do |&action|
        ready = Queue.new
        start = Queue.new
        threads = 2.times.map do
          Thread.new do
            ActiveRecord::Base.connection_pool.with_connection do
              ready << true
              start.pop
              action.call
            end
          end
        end
        Timeout.timeout(10) do
          2.times { ready.pop }
          2.times { start << true }
          threads.map(&:value)
        end
      end
      expect(concurrent.call { CfdiEmailOutbox.reserve_dispatch(operation.id) }).to contain_exactly(:reserved, :recent)
      expect(concurrent.call { CfdiEmailOutbox.begin_preflight(operation.id).first }).to contain_exactly(:started, :busy)
      results = concurrent.call { CfdiEmailLifecycle.claim(operation.id, summary: summary) }
      expect(results.count { |result| result.is_a?(Hash) }).to eq(1)
      expect(results.count(:not_pending)).to eq(1)
      expect(invoice.events.where(kind: "email_dispatch_reserved").count).to eq(1)
      expect(invoice.events.where(kind: "email_preflight_started").count).to eq(1)
      expect(invoice.events.where(kind: "email_started").count).to eq(1)
      expect(operation.reload).to be_status_processing
    ensure
      threads.each(&:kill)
      threads.each(&:join)
      if invoice&.persisted?
        CfdiInvoiceEvent.where(cfdi_invoice_id: invoice.id).delete_all
        CfdiInvoiceOperation.where(cfdi_invoice_id: invoice.id).delete_all
        CfdiInvoice.where(id: invoice.id).delete_all
      end
      ClientFiscalProfile.where(id: profile.id).delete_all if profile&.persisted?
      User.where(id: admin.id).delete_all if admin&.persisted?
      Client.where(id: customer.id).delete_all if customer&.persisted?
    end
  end

  it "crea un solo reintento al recibir solicitudes administrativas simultáneas" do
    customer = profile = admin = invoice = nil
    threads = []
    begin
      customer = create(:client, name: "Prueba reintento #{SecureRandom.hex(12)}")
      profile = create(:client_fiscal_profile, client: customer)
      admin = create(:user, :admin)
      invoice = CfdiInvoice.create!(client: customer, created_by: admin,
                                    receiver_snapshot: profile.attributes.slice("rfc", "legal_name"),
                                    subtotal: 100, tax_amount: 16, total: 116)
      issue = invoice.operations.create!(kind: :issue, attempt: 1, operation_key: SecureRandom.uuid)
      CfdiIssueLifecycle.claim(issue.id)
      CfdiIssueLifecycle.confirm(issue.id, response: { "esValido" => true, "uuid" => SecureRandom.uuid, "idComprobante" => 123 })
      invoice.reload
      previous = invoice.operations.find_by!(kind: :email)
      profile.update_column(:email, "no-es-email")
      CfdiEmailLifecycle.check_recipient(previous.id)
      ready = Queue.new
      start = Queue.new
      threads = 2.times.map do
        Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do
            ready << true
            start.pop
            begin
              CfdiEmailRetry.call(invoice_id: invoice.id, operation_id: previous.id, actor: admin)
              :created
            rescue CfdiEmailRetry::Error
              :refused
            end
          end
        end
      end
      results = Timeout.timeout(10) do
        2.times { ready.pop }
        2.times { start << true }
        threads.map(&:value)
      end
      expect(results).to contain_exactly(:created, :refused)
      expect(invoice.operations.where(kind: :email).count).to eq(2)
      expect(invoice.events.where(kind: "email_retry_requested").count).to eq(1)
    ensure
      threads.each(&:kill)
      threads.each(&:join)
      if invoice&.persisted?
        CfdiInvoiceEvent.where(cfdi_invoice_id: invoice.id).delete_all
        CfdiInvoiceOperation.where(cfdi_invoice_id: invoice.id).delete_all
        CfdiInvoice.where(id: invoice.id).delete_all
      end
      ClientFiscalProfile.where(id: profile.id).delete_all if profile&.persisted?
      User.where(id: admin.id).delete_all if admin&.persisted?
      Client.where(id: customer.id).delete_all if customer&.persisted?
    end
  end
end
