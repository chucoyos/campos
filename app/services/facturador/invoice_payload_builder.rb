module Facturador
  class InvoicePayloadBuilder
    class Error < StandardError; end

    def self.call(invoice:, issuer:, issued_at:)
      new(invoice: invoice, issuer: issuer, issued_at: issued_at).call
    end

    def initialize(invoice:, issuer:, issued_at:)
      @invoice = invoice
      @issuer = issuer
      @issued_at = issued_at
    end

    def call
      invalid! unless @invoice.status_processing? && @invoice.currency == "MXN" && @issued_at.respond_to?(:in_time_zone)
      lines = @invoice.lines.to_a
      invalid! if lines.empty? || lines.any? { |line| !valid_line?(line) }
      subtotal = lines.sum(&:subtotal)
      tax = lines.sum(&:tax_amount)
      total = lines.sum(&:total)
      invalid! unless [ subtotal, tax, total ] == [ @invoice.subtotal, @invoice.tax_amount, @invoice.total ]

      receiver = @invoice.receiver_snapshot
      payload = {
        emisor: issuer_payload,
        receptor: receiver_payload(receiver),
        conceptos: lines.map { |line| concept_payload(line) },
        version: "4.0", fecha: @issued_at.in_time_zone.strftime("%Y-%m-%dT%H:%M:%S"),
        formaPago: required(receiver, "payment_form_code"),
        subTotal: json_amount(subtotal), moneda: @invoice.currency, total: json_amount(total),
        tipoDeComprobante: "I", exportacion: "01",
        metodoPago: required(receiver, "payment_method_code"), lugarExpedicion: required(@issuer, "postal_code"),
        serie: required({ "serie" => ENV["FACTURADOR_SERIE"].to_s.strip }, "serie"),
        descripcionFacturador: "Factura"
      }

      taxable = lines.select { |line| line.tax_object == "02" }
      if taxable.any?
        payload[:impuestos] = {
          totalImpuestosTrasladados: json_amount(tax),
          traslados: [ tax_payload(taxable.sum(&:subtotal), taxable.sum(&:tax_amount)) ]
        }
      end
      payload
    end

    private

    def issuer_payload
      {
        rfc: required(@issuer, "rfc"), nombre: required(@issuer, "legal_name"),
        regimenFiscal: required(@issuer, "tax_regime_code"),
        sucursal: { nombre: "Principal", codigoPostal: required(@issuer, "postal_code"), pais: "MEX" }
      }
    end

    def receiver_payload(receiver)
      {
        rfc: required(receiver, "rfc"), nombre: required(receiver, "legal_name"),
        usoCFDI: required(receiver, "cfdi_use_code"),
        regimenFiscalReceptor: required(receiver, "tax_regime_code"),
        domicilioFiscalReceptor: required(receiver, "postal_code"),
        direccionIDFacturador: 0,
        direccion: { nombre: "Principal", codigoPostal: required(receiver, "postal_code"),
                     pais: required(receiver, "country_code") }
      }
    end

    def concept_payload(line)
      payload = {
        claveProdServ: line.sat_product_code, cantidad: line.quantity,
        claveUnidad: line.sat_unit_code, descripcion: line.description,
        valorUnitario: json_amount(line.unit_price), importe: json_amount(line.subtotal),
        objetoImp: line.tax_object
      }
      payload[:impuestos] = { traslados: [ tax_payload(line.subtotal, line.tax_amount) ] } if line.tax_object == "02"
      payload
    end

    def tax_payload(base, tax)
      { base: json_amount(base), impuesto: "002", tipoFactor: "Tasa", tasaOCuota: "0.160000",
        importe: json_amount(tax) }
    end

    def valid_line?(line)
      return false unless line.valid?
      expected_tax = if line.tax_object == "02"
        (line.subtotal * CfdiInvoiceEstimate::TAX_RATE).round(2, BigDecimal::ROUND_HALF_UP)
      else
        0.to_d
      end
      line.tax_amount == expected_tax
    end

    def json_amount(value)
      number = value.to_f
      invalid! unless number.finite? && BigDecimal(number.to_s) == value
      number
    end

    def required(hash, key)
      value = hash[key] if hash.is_a?(Hash)
      invalid! unless value.is_a?(String) && value.present?
      value
    end

    def invalid!
      raise Error, I18n.t("cfdi_invoices.provider.invalid_payload")
    end
  end
end
