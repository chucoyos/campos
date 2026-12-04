require "rails_helper"

RSpec.describe Facturador::InvoiceXmlSync do
  let(:uuid) { SecureRandom.uuid }
  let(:invoice) do
    CfdiInvoice.create!(
      client: create(:client), created_by: create(:user, :admin),
      subtotal: 100, tax_amount: 16, total: 116,
      issuer_snapshot: { "rfc" => "GOYA780416GM0" },
      receiver_snapshot: { "rfc" => "EKU9003173C9" }
    ).tap do |record|
      record.claim!
      record.uuid = uuid
      record.provider_confirmation_verified = true
      record.confirm_issue!
    end
  end
  let(:xml) do
    <<~XML
      <cfdi:Comprobante xmlns:cfdi="http://www.sat.gob.mx/cfd/4"
                        xmlns:tfd="http://www.sat.gob.mx/TimbreFiscalDigital"
                        Version="4.0" Moneda="MXN" Total="116.00">
        <cfdi:Emisor Rfc="GOYA780416GM0"/>
        <cfdi:Receptor Rfc="EKU9003173C9"/>
        <cfdi:Complemento><tfd:TimbreFiscalDigital UUID="#{uuid}"/></cfdi:Complemento>
      </cfdi:Comprobante>
    XML
  end
  let(:client) { instance_double(Facturador::Client, download_xml: xml) }

  def sync
    described_class.call(invoice_id: invoice.id, client: client, access_token: "token", issuer_id: 123)
  end

  it "guarda el XML correspondiente una sola vez sin alterar la emisión" do
    expect(sync).to eq(:synced)
    expect(invoice.reload.xml_file.download).to eq(xml)
    expect(invoice.events.where(kind: "xml_stored").count).to eq(1)
    expect(sync).to eq(:already_synced)
    expect(client).to have_received(:download_xml).once
    expect(invoice.reload).to be_status_issued
  end

  it "no adjunta documentos que no corresponden a la factura" do
    allow(client).to receive(:download_xml).and_return(xml.sub('Total="116.00"', 'Total="1.00"'))
    expect { sync }.to raise_error(Facturador::InvoiceXmlValidator::Error)
    expect(invoice.reload.xml_file).not_to be_attached
    expect(invoice.events.where(kind: "xml_stored")).to be_empty
  end

  it "elimina el blob subido si no se puede registrar el evento" do
    invoice
    allow_any_instance_of(CfdiInvoiceEvent).to receive(:valid?).and_return(false)
    expect {
      expect { sync }.to raise_error(ActiveRecord::RecordInvalid)
    }.not_to change(ActiveStorage::Blob, :count)
    expect(invoice.reload.xml_file).not_to be_attached
  end

  it "no descarga facturas con resultado incierto" do
    invoice = CfdiInvoice.create!(client: create(:client), created_by: create(:user, :admin),
                                  subtotal: 0, tax_amount: 0, total: 0)
    invoice.claim!
    invoice.mark_uncertain!
    expect { described_class.call(invoice_id: invoice.id, client: client, access_token: "token", issuer_id: 123) }
      .to raise_error(described_class::Error)
    expect(client).not_to have_received(:download_xml)
  end
end
