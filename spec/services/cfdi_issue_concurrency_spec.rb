require "rails_helper"
require "timeout"

RSpec.describe "Reclamo concurrente de emisión CFDI" do
  self.use_transactional_tests = false

  it "reclama una sola vez la operación" do
    client = admin = invoice = operation = nil
    threads = []
    begin
      client = create(:client, name: "Prueba CFDI #{SecureRandom.hex(12)}")
      admin = create(:user, :admin)
      invoice = CfdiInvoice.create!(client: client, created_by: admin, subtotal: 100, tax_amount: 16, total: 116)
      operation = invoice.operations.create!(kind: :issue, attempt: 1, operation_key: SecureRandom.uuid)
      ready = Queue.new
      start = Queue.new
      threads = 2.times.map do
        Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do
            ready << true
            start.pop
            CfdiIssueLifecycle.claim(operation.id)
          end
        end
      end
      results = Timeout.timeout(10) do
        2.times { ready.pop }
        2.times { start << true }
        threads.map(&:value)
      end

      expect(results).to contain_exactly(:claimed, :not_pending)
      expect(invoice.events.where(kind: "issue_started").count).to eq(1)
      expect(operation.reload).to be_status_processing
    ensure
      begin
        threads.each(&:kill)
        threads.each(&:join)
      ensure
        CfdiInvoiceEvent.where(cfdi_invoice_id: invoice.id).delete_all if invoice&.persisted?
        CfdiInvoiceOperation.where(id: operation.id).delete_all if operation&.persisted?
        CfdiInvoice.where(id: invoice.id).delete_all if invoice&.persisted?
        User.where(id: admin.id).delete_all if admin&.persisted?
        Client.where(id: client.id).delete_all if client&.persisted?
      end
    end
  end

  it "serializa la edición y el reclamo sin enviar una versión parcial" do
    client = admin = invoice = profile = nil
    threads = []
    begin
      client = create(:client, name: "Prueba CFDI #{SecureRandom.hex(12)}")
      profile = create(:client_fiscal_profile, client: client)
      admin = create(:user, :admin)
      service = ServiceCatalogItem.find_by!(kind: "truck_to_yard")
      lines = [ { service_catalog_item_id: service.id, description: "Original", quantity: "1", unit_price: "100.00" } ]
      invoice = CfdiInvoicePreparation.call(actor: admin, client_id: client.id, lines: lines)
      operation_id = invoice.operations.sole.id
      version = invoice.lock_version
      updated_lines = lines.map { |line| line.merge(description: "Corregida", quantity: "2") }
      ready = Queue.new
      start = Queue.new
      threads = [
        Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do
            ready << true
            start.pop
            begin
              CfdiInvoicePreparation.update(actor: admin, invoice_id: invoice.id, lock_version: version,
                                            client_id: client.id, lines: updated_lines)
              :updated
            rescue CfdiInvoicePreparation::Error => error
              raise unless error.message == I18n.t("cfdi_invoices.preparation.not_editable")
              :not_editable
            end
          end
        end,
        Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do
            ready << true
            start.pop
            CfdiIssueLifecycle.claim(operation_id)
          end
        end
      ]
      edit_result, claim_result = Timeout.timeout(10) do
        2.times { ready.pop }
        2.times { start << true }
        threads.map(&:value)
      end

      expect(claim_result).to eq(:claimed)
      expect(invoice.reload).to be_status_processing
      if edit_result == :updated
        expect(invoice).to have_attributes(subtotal: 200, tax_amount: 32, total: 232)
        expect(invoice.lines.sole).to have_attributes(description: "Corregida", quantity: 2)
        expect(invoice.events.where(kind: "proforma_updated").count).to eq(1)
      else
        expect(edit_result).to eq(:not_editable)
        expect(invoice).to have_attributes(subtotal: 100, tax_amount: 16, total: 116)
        expect(invoice.lines.sole).to have_attributes(description: "Original", quantity: 1)
        expect(invoice.events.where(kind: "proforma_updated")).to be_empty
      end
    ensure
      begin
        threads.each(&:kill)
        threads.each(&:join)
      ensure
        if invoice&.persisted?
          CfdiInvoiceEvent.where(cfdi_invoice_id: invoice.id).delete_all
          CfdiInvoiceLine.where(cfdi_invoice_id: invoice.id).delete_all
          CfdiInvoiceOperation.where(cfdi_invoice_id: invoice.id).delete_all
          CfdiInvoice.where(id: invoice.id).delete_all
        end
        ClientFiscalProfile.where(id: profile.id).delete_all if profile&.persisted?
        User.where(id: admin.id).delete_all if admin&.persisted?
        Client.where(id: client.id).delete_all if client&.persisted?
      end
    end
  end
end
