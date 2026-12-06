require "nokogiri"

module Facturador
  class InvoiceXmlValidator
    class Error < StandardError; end

    MAX_BYTES = 5.megabytes
    NAMESPACES = {
      "cfdi" => "http://www.sat.gob.mx/cfd/4",
      "tfd" => "http://www.sat.gob.mx/TimbreFiscalDigital"
    }.freeze

    def self.call(invoice:, xml:)
      raise Error, I18n.t("cfdi_invoices.documents.empty_xml") if xml.is_a?(String) && xml.empty?
      invalid! unless xml.is_a?(String) && xml.bytesize.positive? && xml.bytesize <= MAX_BYTES
      document = Nokogiri::XML(xml) { |options| options.strict.nonet }
      invalid! if document.internal_subset || document.external_subset

      comprobantes = document.xpath("/cfdi:Comprobante", NAMESPACES)
      stamps = document.xpath("/cfdi:Comprobante/cfdi:Complemento/tfd:TimbreFiscalDigital", NAMESPACES)
      issuers = document.xpath("/cfdi:Comprobante/cfdi:Emisor", NAMESPACES)
      receivers = document.xpath("/cfdi:Comprobante/cfdi:Receptor", NAMESPACES)
      invalid! unless [ comprobantes, stamps, issuers, receivers ].all? { |nodes| nodes.one? }
      invalid! unless document.xpath("//tfd:TimbreFiscalDigital", NAMESPACES).one?

      comprobante = comprobantes.first
      stamp = stamps.first
      total = comprobante["Total"].to_s
      invalid! unless total.match?(/\A[0-9]{1,18}(?:\.[0-9]{1,6})?\z/)
      issuer_rfc = invoice.issuer_snapshot["rfc"] if invoice.issuer_snapshot.is_a?(Hash)
      receiver_rfc = invoice.receiver_snapshot["rfc"] if invoice.receiver_snapshot.is_a?(Hash)
      invalid! unless invoice.uuid.is_a?(String) && CfdiInvoice::UUID_FORMAT.match?(invoice.uuid) &&
                      issuer_rfc.is_a?(String) && issuer_rfc.present? &&
                      receiver_rfc.is_a?(String) && receiver_rfc.present? &&
                      comprobante["Version"] == "4.0" && comprobante["Moneda"] == invoice.currency &&
                      BigDecimal(total) == invoice.total &&
                      stamp["UUID"].to_s.casecmp?(invoice.uuid) &&
                      issuers.first["Rfc"].to_s.casecmp?(issuer_rfc) &&
                      receivers.first["Rfc"].to_s.casecmp?(receiver_rfc)
      true
    rescue Nokogiri::XML::SyntaxError
      raise Error, I18n.t("cfdi_invoices.documents.invalid_xml"), cause: nil
    end

    def self.invalid!
      raise Error, I18n.t("cfdi_invoices.documents.invalid_xml")
    end
    private_class_method :invalid!
  end
end
