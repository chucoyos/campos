class CfdiInvoicePreparation
  class Error < StandardError; end
  class NotEditable < Error; end

  RECEIVER_FIELDS = %w[rfc legal_name tax_regime_code cfdi_use_code payment_form_code payment_method_code
                       country_code state postal_code street neighborhood exterior_number interior_number municipality].freeze
  LINE_FIELDS = %w[service_catalog_item_id service_name sat_product_code sat_unit_code tax_object
                   description quantity unit_price subtotal tax_amount total].freeze

  def self.call(actor:, client_id:, lines:)
    validate_actor_and_lines!(actor, lines)
    CfdiInvoice.transaction do
      invoice = build_invoice(actor: actor, client_id: client_id, lines: lines)
      invoice.save!
      invoice.operations.create!(kind: :issue, attempt: 1, operation_key: SecureRandom.uuid)
      invoice
    end
  end

  def self.update(actor:, invoice_id:, lock_version:, client_id:, lines:)
    validate_actor_and_lines!(actor, lines)
    CfdiInvoice.transaction do
      invoice = CfdiInvoice.lock.find(invoice_id)
      ensure_editable!(invoice)
      unless lock_version.to_s.match?(/\A[0-9]+\z/) && invoice.lock_version.to_s == lock_version.to_s
        raise Error, I18n.t("cfdi_invoices.preparation.stale")
      end

      candidate = build_invoice(actor: invoice.created_by, client_id: client_id, lines: lines)
      raise ActiveRecord::RecordInvalid, candidate unless candidate.valid?

      previous = {
        client_id: invoice.client_id, receiver: invoice.receiver_snapshot, subtotal: invoice.subtotal.to_s("F"),
        tax_amount: invoice.tax_amount.to_s("F"), total: invoice.total.to_s("F"),
        lines: invoice.lines.order(:id).map { |line| line.attributes.slice(*LINE_FIELDS) }
      }
      invoice.lines.each(&:destroy!)
      invoice.assign_attributes(client: candidate.client, receiver_snapshot: candidate.receiver_snapshot,
                                subtotal: candidate.subtotal, tax_amount: candidate.tax_amount, total: candidate.total)
      candidate.lines.each { |line| invoice.lines.build(line.attributes.slice(*LINE_FIELDS)) }
      invoice.save!
      raise Error, I18n.t("cfdi_invoices.preparation.update_failed") unless invoice.touch
      invoice.events.create!(actor: actor, kind: "proforma_updated", details: { previous: previous })
      invoice
    end
  end

  def self.destroy(actor:, invoice_id:)
    raise Error, I18n.t("cfdi_invoices.preparation.unauthorized") unless actor&.admin?
    CfdiInvoice.transaction do
      invoice = CfdiInvoice.lock.find(invoice_id)
      ensure_editable!(invoice)
      CfdiInvoiceEvent.where(cfdi_invoice_id: invoice.id).delete_all
      CfdiInvoiceOperation.where(cfdi_invoice_id: invoice.id).delete_all
      CfdiInvoiceLine.where(cfdi_invoice_id: invoice.id).delete_all
      invoice.reload.destroy!
    end
  end

  def self.ensure_editable!(invoice)
    operations = invoice.operations.where(kind: :issue).order(:id).lock.to_a
    active = operations.select(&:status_pending?)
    operation = active.sole if active.one?
    return if invoice.status_queued? && invoice.uuid.blank? && invoice.provider_id.blank? &&
              operation&.status_pending? && operation.started_at.nil? && operation.finished_at.nil? &&
              operation.request_snapshot.nil? && operation.response_snapshot.nil? &&
              !operation.events.exists?(kind: "issue_requested")

    raise NotEditable, I18n.t("cfdi_invoices.preparation.not_editable")
  end
  private_class_method :ensure_editable!

  def self.validate_actor_and_lines!(actor, lines)
    raise Error, I18n.t("cfdi_invoices.preparation.unauthorized") unless actor&.admin?
    raise Error, I18n.t("cfdi_invoices.estimate.no_lines") if lines.blank?
  end
  private_class_method :validate_actor_and_lines!

  def self.build_invoice(actor:, client_id:, lines:)
    client = Client.find(client_id)
    profile = ClientFiscalProfile.lock.find_by(client_id: client.id)
    unless profile && (profile.valid? || (profile.errors.attribute_names - [ :email ]).empty?)
      raise Error, I18n.t("cfdi_invoices.preparation.invalid_profile")
    end

    invoice = CfdiInvoice.new(client: client, created_by: actor, receiver_snapshot: profile.attributes.slice(*RECEIVER_FIELDS))
    service_ids = lines.map { |attributes| attributes.fetch(:service_catalog_item_id) }
    services = ServiceCatalogItem.active.where(id: service_ids).order(:id).lock.index_by { |item| item.id.to_s }
    lines.each do |attributes|
      service = services[attributes.fetch(:service_catalog_item_id).to_s]
      raise Error, I18n.t("cfdi_invoices.preparation.invalid_service") unless service

      invoice.lines.build(
        service_catalog_item: service, service_name: service.name, sat_product_code: service.sat_product_code,
        sat_unit_code: service.sat_unit_code, tax_object: service.tax_object,
        description: attributes.fetch(:description), quantity: attributes.fetch(:quantity),
        unit_price: attributes.fetch(:unit_price)
      )
    end
    CfdiInvoiceEstimate.call(invoice)
  end
  private_class_method :build_invoice
end
