require "rails_helper"

RSpec.describe Facturador::InvoiceXmlValidator do
  let(:uuid) { SecureRandom.uuid }
  let(:invoice) do
    CfdiInvoice.new(uuid: uuid, currency: "MXN", subtotal: 100, tax_amount: 16, total: 116,
                    issuer_snapshot: { "rfc" => "GOYA780416GM0" },
                    receiver_snapshot: { "rfc" => "EKU9003173C9" })
  end
  let(:xml) do
    <<~XML
      <cfdi:Comprobante xmlns:cfdi="http://www.sat.gob.mx/cfd/4"
                        xmlns:tfd="http://www.sat.gob.mx/TimbreFiscalDigital"
                        Version="4.0" Moneda="MXN" Total="116.00">
        <cfdi:Emisor Rfc="GOYA780416GM0"/>
        <cfdi:Receptor Rfc="EKU9003173C9"/>
        <cfdi:Complemento><tfd:TimbreFiscalDigital UUID="#{uuid.upcase}"/></cfdi:Complemento>
      </cfdi:Comprobante>
    XML
  end

  it "acepta un XML con identidad y total correspondientes" do
    expect(described_class.call(invoice: invoice, xml: xml)).to be(true)
  end

  it "rechaza UUID, emisor, receptor o importe distintos" do
    [
      xml.sub(uuid.upcase, SecureRandom.uuid),
      xml.sub("GOYA780416GM0", "AAA010101AAA"),
      xml.sub("EKU9003173C9", "AAA010101AAA"),
      xml.sub('Total="116.00"', 'Total="115.00"')
    ].each do |invalid|
      expect { described_class.call(invoice: invoice, xml: invalid) }.to raise_error(described_class::Error)
    end
  end

  it "distingue una respuesta vacía del proveedor de un XML inválido" do
    expect { described_class.call(invoice: invoice, xml: "") }
      .to raise_error(described_class::Error, I18n.t("cfdi_invoices.documents.empty_xml"))
  end

  it "rechaza XML malformado, un DTD y contenido excesivo" do
    invalid_xml = [ "<broken", "<!DOCTYPE a [<!ENTITY x SYSTEM 'file:///etc/passwd'>]><a>&x;</a>",
                    "x" * (described_class::MAX_BYTES + 1) ]
    invalid_xml.each do |invalid|
      expect { described_class.call(invoice: invoice, xml: invalid) }.to raise_error(described_class::Error)
    end
  end

  it "rechaza timbres adicionales incluso fuera del complemento" do
    duplicate = xml.sub("</cfdi:Comprobante>", "<tfd:TimbreFiscalDigital UUID=\"#{uuid}\"/></cfdi:Comprobante>")
    expect { described_class.call(invoice: invoice, xml: duplicate) }.to raise_error(described_class::Error)
  end

  it "rechaza comprobantes sin UUID de referencia o sin identidad fiscal" do
    invoice.uuid = nil
    expect { described_class.call(invoice: invoice, xml: xml) }.to raise_error(described_class::Error)
    invoice.uuid = uuid
    invoice.issuer_snapshot = {}
    expect { described_class.call(invoice: invoice, xml: xml) }.to raise_error(described_class::Error)
  end
end
