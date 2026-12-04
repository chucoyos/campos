require "stringio"

module Facturador
  class InvoiceXmlSync
    class Error < StandardError; end

    def self.call(invoice_id:, client:, access_token:, issuer_id:, actor: nil)
      invoice = CfdiInvoice.find(invoice_id)
      validate_invoice!(invoice)
      return :already_synced if invoice.xml_file.attached?

      xml = client.download_xml(access_token: access_token, issuer_id: issuer_id, uuid: invoice.uuid)
      InvoiceXmlValidator.call(invoice: invoice, xml: xml)
      blob = ActiveStorage::Blob.create_and_upload!(
        io: StringIO.new(xml), filename: "#{invoice.uuid}.xml", content_type: "application/xml", identify: false
      )
      result = nil
      begin
        result = invoice.with_lock do
          validate_invoice!(invoice)
          InvoiceXmlValidator.call(invoice: invoice, xml: xml)
          next :already_synced if invoice.xml_file.attached?

          raise Error, I18n.t("cfdi_invoices.documents.storage_failed") unless invoice.xml_file.attach(blob)
          invoice.events.create!(actor: actor, kind: "xml_stored")
          :synced
        end
      ensure
        blob.purge unless result == :synced
      end
      result
    end

    def self.validate_invoice!(invoice)
      return if invoice.status_issued? && invoice.uuid.present?

      raise Error, I18n.t("cfdi_invoices.documents.not_syncable")
    end
    private_class_method :validate_invoice!
  end
end
