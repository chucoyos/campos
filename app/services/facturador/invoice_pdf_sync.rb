require "stringio"

module Facturador
  class InvoicePdfSync
    class Error < StandardError; end

    PDF_MAGIC = "%PDF-".b.freeze

    def self.call(invoice_id:, client:, access_token:, issuer_id:, actor: nil)
      invoice = CfdiInvoice.find(invoice_id)
      validate_invoice!(invoice)
      return :already_synced if invoice.pdf_file.attached?

      client.generate_pdf(access_token: access_token, issuer_id: issuer_id, uuid: invoice.uuid)
      url = client.pdf_url(access_token: access_token, issuer_id: issuer_id, uuid: invoice.uuid)
      pdf = client.download_pdf(url: url)
      validate_pdf!(pdf)

      blob = ActiveStorage::Blob.create_and_upload!(
        io: StringIO.new(pdf), filename: "#{invoice.uuid}.pdf", content_type: "application/pdf", identify: false
      )
      result = nil
      begin
        result = invoice.with_lock do
          validate_invoice!(invoice)
          next :already_synced if invoice.pdf_file.attached?

          raise Error, I18n.t("cfdi_invoices.documents.storage_failed") unless invoice.pdf_file.attach(blob)
          invoice.events.create!(actor: actor, kind: "pdf_stored")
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

    def self.validate_pdf!(pdf)
      valid = pdf.is_a?(String) && pdf.bytesize.positive? &&
              pdf.bytesize <= Client::PDF_MAX_BYTES && pdf.b.start_with?(PDF_MAGIC)
      raise Error, I18n.t("cfdi_invoices.documents.invalid_pdf") unless valid
    end
    private_class_method :validate_pdf!
  end
end
