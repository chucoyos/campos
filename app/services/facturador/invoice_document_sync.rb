module Facturador
  class InvoiceDocumentSync
    def self.call(invoice_id:, actor: nil, client: Client.from_env)
      token = client.token.fetch("access_token")
      issuer_id = client.issuer_id(access_token: token)

      xml = InvoiceXmlSync.call(invoice_id: invoice_id, client: client, access_token: token,
                                issuer_id: issuer_id, actor: actor)
      pdf = InvoicePdfSync.call(invoice_id: invoice_id, client: client, access_token: token,
                                issuer_id: issuer_id, actor: actor)
      { xml: xml, pdf: pdf }
    end
  end
end
