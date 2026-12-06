module Facturador
  class ReconcileUncertainIssueService
    class Error < StandardError; end

    # The sandbox does not reliably return rows for narrow windows (a window starting mid-day missed a
    # CFDI that a midnight-based window found), so the search starts at the start of the previous day.
    SEARCH_DAYS_BEFORE = 1
    SEARCH_DAYS_AFTER = 1
    SEARCH_TAKE = 100

    def self.candidates(invoice:, client:)
      new(invoice: invoice, client: client).candidates
    end

    def self.link!(invoice:, client:, uuid:)
      new(invoice: invoice, client: client).link!(uuid: uuid)
    end

    def self.auto_link!(invoice:, client:)
      new(invoice: invoice, client: client).auto_link!
    end

    # El proveedor entrega la fecha sin zona horaria y con ~1 hora de diferencia frente al inicio local.
    WINDOW_BEFORE_START = 30.minutes
    WINDOW_AFTER_START = 2.hours

    def initialize(invoice:, client:)
      @invoice = invoice
      @client = client
    end

    def candidates
      find_matches(uncertain_operation!)
    end

    def link!(uuid:)
      raise Error, I18n.t("cfdi_invoices.reconciliation.invalid_uuid") unless uuid.is_a?(String) && CfdiInvoice::UUID_FORMAT.match?(uuid)

      operation = uncertain_operation!
      match = find_matches(operation).find { |item| item[:uuid] == uuid.downcase }
      raise Error, I18n.t("cfdi_invoices.reconciliation.no_match") unless match

      confirm!(operation, match)
    end

    # Solo confirma cuando hay exactamente un comprobante en la ventana; con cero o varios no toca nada.
    def auto_link!
      operation = uncertain_operation!
      matches = find_matches(operation).select { |item| within_window?(item, operation) }
      return :no_match if matches.empty?
      return :ambiguous if matches.many?

      confirm!(operation, matches.first)
      :confirmed
    end

    private

    def confirm!(operation, match)
      response = { "esValido" => true, "uuid" => match[:uuid], "idComprobante" => match[:provider_id], "folio" => match[:folio] }
      CfdiIssueLifecycle.confirm(operation.id, response: response)
    end

    def within_window?(item, operation)
      issued_at = Time.zone.parse(item[:issued_at].to_s)
      return false unless issued_at

      issued_at.between?(operation.started_at - WINDOW_BEFORE_START, operation.started_at + WINDOW_AFTER_START)
    rescue ArgumentError
      false
    end

    def uncertain_operation!
      raise Error, I18n.t("cfdi_invoices.reconciliation.not_uncertain") unless @invoice.status_uncertain?

      operation = @invoice.operations.where(kind: "issue").order(attempt: :desc).first
      unless operation&.status_uncertain? && operation.started_at.present?
        raise Error, I18n.t("cfdi_invoices.reconciliation.not_uncertain")
      end

      operation
    end

    def find_matches(operation)
      serie = ENV["FACTURADOR_SERIE"].to_s
      total = BigDecimal(@invoice.total.to_s)
      known_uuids = CfdiInvoice.where.not(uuid: nil).pluck(:uuid).map(&:downcase)

      token = @client.token.fetch("access_token")
      issuer_id = @client.issuer_id(access_token: token)
      response = @client.search_invoices(
        access_token: token,
        issuer_id: issuer_id,
        from: (operation.started_at.beginning_of_day - SEARCH_DAYS_BEFORE.days).to_i,
        to: (Time.current + SEARCH_DAYS_AFTER.days).to_i,
        take: SEARCH_TAKE
      )
      rows = response.is_a?(Hash) ? response["resumenComprobante"] : nil
      raise Error, I18n.t("cfdi_invoices.reconciliation.invalid_response") unless rows.is_a?(Array)

      rows.filter_map do |item|
        next unless item.is_a?(Hash)
        next unless item["serie"].to_s == serie && item["estatus"].to_s == "Emitido"
        next unless item["uuid"].is_a?(String) && CfdiInvoice::UUID_FORMAT.match?(item["uuid"])
        next unless BigDecimal(item["total"].to_s) == total
        next if known_uuids.include?(item["uuid"].downcase)
        next unless item["idResumenComprobante"].to_s.match?(/\A[1-9][0-9]{0,18}\z/)

        {
          uuid: item["uuid"].downcase,
          provider_id: item["idResumenComprobante"].to_s,
          folio: item["folio"],
          issued_at: item["fecha"],
          total: total
        }
      end
    end
  end
end
