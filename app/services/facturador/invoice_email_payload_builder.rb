require "bigdecimal"
require "date"

module Facturador
  class InvoiceEmailPayloadBuilder
    class Error < StandardError; end

    def self.call(invoice:, summary:, recipient:)
      invalid! unless invoice.status_issued? && invoice.uuid.is_a?(String) &&
                      CfdiInvoice::UUID_FORMAT.match?(invoice.uuid) && invoice.receiver_snapshot.is_a?(Hash) &&
                      summary.is_a?(Hash) && recipient.is_a?(String) && recipient.present?
      uuid = summary["uuid"]
      rfc = summary["receptorRfc"]
      receiver_rfc = invoice.receiver_snapshot["rfc"]
      receiver_name = invoice.receiver_snapshot["legal_name"]
      invalid! unless uuid.is_a?(String) && uuid.casecmp?(invoice.uuid) &&
                      rfc.is_a?(String) && receiver_rfc.is_a?(String) && rfc.casecmp?(receiver_rfc) &&
                      receiver_name.is_a?(String) && receiver_name.present? &&
                      summary["idResumenComprobante"].to_s.match?(/\A[1-9][0-9]{0,18}\z/) &&
                      summary["satTipoDeComprobante"] == "I"
      date = summary["fecha"]
      invalid! unless date.is_a?(String) && date.length <= 64 && valid_date?(date)
      total = parse_total(summary["total"])
      invalid! unless total == invoice.total
      json_total = total.to_f
      invalid! unless json_total.finite? && BigDecimal(json_total.to_s) == total

      {
        "asunto" => I18n.t("cfdi_invoices.email.subject"),
        "cc" => "",
        "mensaje" => I18n.t("cfdi_invoices.email.message"),
        "para" => recipient,
        "responderA" => recipient,
        "cfdi" => {
          "seleccionado" => false, "fecha" => date, "uuid" => invoice.uuid, "total" => json_total,
          "receptorNombre" => receiver_name, "serie" => optional_reference(summary["serie"]),
          "folio" => optional_reference(summary["folio"]),
          "idResumenComprobante" => summary["idResumenComprobante"].to_i,
          "receptorRfc" => receiver_rfc, "satTipoDeComprobante" => "I"
        }
      }
    end

    def self.valid_date?(value)
      DateTime.iso8601(value)
      true
    rescue Date::Error
      false
    end
    private_class_method :valid_date?

    def self.parse_total(value)
      text = value.is_a?(BigDecimal) ? value.to_s("F") : value.to_s
      invalid! unless text.match?(/\A[0-9]{1,18}(?:\.[0-9]{1,6})?\z/)
      BigDecimal(text)
    end
    private_class_method :parse_total

    def self.optional_reference(value)
      return if value.nil?
      text = value.to_s
      invalid! unless text.match?(/\A[A-Za-z0-9_-]{1,64}\z/)
      text
    end
    private_class_method :optional_reference

    def self.invalid!
      raise Error, I18n.t("cfdi_invoices.email.invalid_summary")
    end
    private_class_method :invalid!
  end
end
