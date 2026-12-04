require "rails_helper"
require "timeout"

RSpec.describe "Recuperación concurrente de emisión CFDI" do
  self.use_transactional_tests = false

  it "registra una sola solicitud y reserva un solo despacho y preflight entre dos procesos" do
    client = admin = invoice = nil
    threads = []
    begin
      issuer = { "rfc" => "TEST", "legal_name" => "Emisor", "tax_regime_code" => "612", "postal_code" => "77500" }
      allow(CfdiIssueOutbox).to receive(:enabled?).and_return(true)
      allow(CfdiIssueOutbox).to receive(:configured_issuer).and_return(issuer)
      client = create(:client, name: "Prueba outbox #{SecureRandom.hex(12)}")
      admin = create(:user, :admin)
      invoice = CfdiInvoice.create!(client: client, created_by: admin, subtotal: 0, tax_amount: 0, total: 0)
      operation = invoice.operations.create!(kind: :issue, attempt: 1, operation_key: SecureRandom.uuid)
      version = invoice.lock_version
      ready = Queue.new
      start = Queue.new
      threads = 2.times.map do
        Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do
            ready << true
            start.pop
            CfdiIssueOutbox.request(operation_id: operation.id, actor: admin, lock_version: version, issuer: issuer)
          end
        end
      end
      requests = Timeout.timeout(10) do
        2.times { ready.pop }
        2.times { start << true }
        threads.map(&:value)
      end
      expect(requests).to contain_exactly(:requested, :already_requested)
      expect(operation.events.where(kind: "issue_requested").count).to eq(1)

      ready = Queue.new
      start = Queue.new
      threads = 2.times.map do
        Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do
            ready << true
            start.pop
            [ CfdiIssueOutbox.reserve_dispatch(operation.id), CfdiIssueOutbox.begin_preflight(operation.id).first ]
          end
        end
      end
      results = Timeout.timeout(10) do
        2.times { ready.pop }
        2.times { start << true }
        threads.map(&:value)
      end
      expect(results.map(&:first)).to contain_exactly(:reserved, :recent)
      expect(results.map(&:last)).to contain_exactly(:started, :busy)
      expect(operation.events.where(kind: "issue_dispatch_reserved").count).to eq(1)
      expect(operation.events.where(kind: "issue_preflight_started").count).to eq(1)
    ensure
      begin
        threads.each(&:kill)
        threads.each(&:join)
      ensure
        if invoice&.persisted?
          CfdiInvoiceEvent.where(cfdi_invoice_id: invoice.id).delete_all
          CfdiInvoiceOperation.where(cfdi_invoice_id: invoice.id).delete_all
          CfdiInvoice.where(id: invoice.id).delete_all
        end
        User.where(id: admin.id).delete_all if admin&.persisted?
        Client.where(id: client.id).delete_all if client&.persisted?
      end
    end
  end
end
