namespace :campos do
  namespace :cfdi do
    desc "Concilia una emisión incierta. Sin UUID lista candidatos; con UUID=... registra ese comprobante. Uso: INVOICE_ID=1 [UUID=...] bin/rails campos:cfdi:reconcile_uncertain"
    task reconcile_uncertain: :environment do
      invoice = CfdiInvoice.find(ENV.fetch("INVOICE_ID"))
      client = Facturador::Client.from_env

      if ENV["UUID"].present?
        Facturador::ReconcileUncertainIssueService.link!(invoice: invoice, client: client, uuid: ENV["UUID"])
        puts "Factura #{invoice.id} confirmada con UUID #{invoice.reload.uuid} (estatus: #{invoice.status})"
      else
        candidates = Facturador::ReconcileUncertainIssueService.candidates(invoice: invoice, client: client)
        if candidates.empty?
          puts "Sin candidatos para la factura #{invoice.id}. No se registró ningún comprobante."
        else
          candidates.each do |item|
            puts [ item[:uuid], item[:folio], item[:issued_at], item[:total].to_s("F") ].join(" | ")
          end
          puts "Para registrar uno, ejecuta de nuevo con UUID=<uuid>."
        end
      end
    end
  end
end
