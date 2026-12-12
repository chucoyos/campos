class CfdiInvoicesController < ApplicationController
  def index
    authorize CfdiInvoice
    @pagy, @invoices = paginate(apply_filters(policy_scope(CfdiInvoice).includes(:client, :operations).order(created_at: :desc, id: :desc)))
  end

  def issuing
    authorize CfdiInvoice, :index?
    render partial: "cfdi_invoices/issue_progress",
           locals: { invoices: CfdiInvoice.issuing_for(current_user.id).order(:id) },
           layout: false
  end

  def issue_notices
    authorize CfdiInvoice, :index?
    ids = Array(params[:ids]).first(50).select { |id| id.is_a?(String) && id.match?(/\A[1-9][0-9]{0,18}\z/) }
    requested = CfdiInvoiceEvent.where(kind: "issue_requested", actor_id: current_user.id)
                                .select(:cfdi_invoice_operation_id)
    operations = CfdiInvoiceOperation.where(id: ids, kind: :issue, cfdi_invoice_id: policy_scope(CfdiInvoice).select(:id))
                                     .where(id: requested)
    confirmed = CfdiInvoiceEvent.where(kind: "issue_succeeded", cfdi_invoice_operation_id: operations.select(:id))
                                .pluck(:cfdi_invoice_operation_id).to_set
    response.headers["Cache-Control"] = "no-store"
    render json: operations.map { |operation|
      { id: operation.id.to_s, status: confirmed.include?(operation.id) && operation.status_succeeded? ? "confirmed" : operation.status }
    }
  end

  def cancelling
    authorize CfdiInvoice, :index?
    render partial: "cfdi_invoices/cancel_progress",
           locals: { invoices: CfdiInvoice.cancelling_for(current_user.id).order(:id) },
           layout: false
  end

  def show
    @invoice = policy_scope(CfdiInvoice).includes(:client, :lines, :operations).find(params[:id])
    authorize @invoice
    @events = @invoice.events.order(created_at: :desc, id: :desc).limit(30)
    @issue_operation = @invoice.operations.select(&:kind_issue?).max_by(&:attempt)
    @cancel_operation = @invoice.operations.select(&:kind_cancel?).max_by(&:attempt)
    @issue_requested = @issue_operation&.events&.exists?(kind: "issue_requested")
    if policy(@invoice).request_issue? || policy(@invoice).retry_issue?
      @issuer = CfdiIssueOutbox.configured_issuer
    end
  end

  def new
    authorize CfdiInvoice
    @client_id = params[:client_id]
    load_options
  end

  def create
    authorize CfdiInvoice
    read_submission
    invoice = CfdiInvoicePreparation.call(actor: current_user, client_id: @client_id, lines: @lines)
    redirect_to invoice, notice: t("flash.cfdi_invoices.prepared")
  rescue CfdiInvoicePreparation::Error, ArgumentError => error
    @error = error.message
    load_options
    render :new, status: :unprocessable_entity
  rescue ActiveRecord::RecordInvalid
    @error = t("cfdi_invoices.ui.invalid_values")
    load_options
    render :new, status: :unprocessable_entity
  end

  def edit
    @invoice = policy_scope(CfdiInvoice).find(params[:id])
    authorize_edit
    return if performed?
    @client_id = @invoice.client_id
    @lock_version = @invoice.lock_version
    @lines = @invoice.lines.order(:id).map do |line|
      { service_catalog_item_id: line.service_catalog_item_id, description: line.description,
        quantity: line.quantity, unit_price: line.unit_price.to_s("F") }
    end
    load_options
  end

  def update
    @invoice = policy_scope(CfdiInvoice).find(params[:id])
    authorize_edit
    return if performed?
    read_submission
    invoice = CfdiInvoicePreparation.update(actor: current_user, invoice_id: @invoice.id, lock_version: @lock_version,
                                             client_id: @client_id, lines: @lines)
    redirect_to invoice, notice: t("flash.cfdi_invoices.updated")
  rescue CfdiInvoicePreparation::NotEditable => error
    redirect_to @invoice, alert: error.message
  rescue CfdiInvoicePreparation::Error, ArgumentError => error
    @error = error.message
    load_options
    render :edit, status: :unprocessable_entity
  rescue ActiveRecord::RecordInvalid
    @error = t("cfdi_invoices.ui.invalid_values")
    load_options
    render :edit, status: :unprocessable_entity
  end

  def destroy
    @invoice = policy_scope(CfdiInvoice).find(params[:id])
    authorize @invoice
    CfdiInvoicePreparation.destroy(actor: current_user, invoice_id: @invoice.id)
    redirect_to cfdi_invoices_path, notice: t("flash.cfdi_invoices.destroyed")
  rescue CfdiInvoicePreparation::NotEditable => error
    redirect_to @invoice, alert: error.message
  rescue CfdiInvoicePreparation::Error => error
    redirect_to cfdi_invoices_path, alert: error.message
  end

  def retry_email
    @invoice = policy_scope(CfdiInvoice).find(params[:id])
    authorize @invoice, :retry_email?
    CfdiEmailRetry.call(invoice_id: @invoice.id, operation_id: params[:email_operation_id], actor: current_user)
    redirect_to @invoice, notice: t("flash.cfdi_invoices.email_retry_requested")
  rescue CfdiEmailRetry::Error => error
    redirect_to @invoice, alert: error.message
  end

  def resend_email
    @invoice = policy_scope(CfdiInvoice).find(params[:id])
    authorize @invoice, :resend_email?
    CfdiEmailResend.call(invoice_id: @invoice.id, actor: current_user)
    redirect_to @invoice, notice: t("flash.cfdi_invoices.email_resend_requested")
  rescue CfdiEmailResend::Error => error
    redirect_to @invoice, alert: error.message
  end

  def request_issue
    @invoice = policy_scope(CfdiInvoice).find(params[:id])
    authorize @invoice, :request_issue?
    operations = @invoice.operations.where(kind: :issue, status: :pending).to_a
    raise CfdiIssueOutbox::Error, t("cfdi_invoices.issue.inconsistent_pending") unless operations.one?

    issuer = params[:issuer]
    issuer = issuer.permit(*CfdiIssueOutbox::ISSUER_ENV.keys).to_h if issuer.is_a?(ActionController::Parameters)
    result = CfdiIssueOutbox.request(operation_id: operations.sole.id, actor: current_user,
                                    lock_version: params[:lock_version], issuer: issuer)
    flash[:cfdi_issue_tracking] = operations.sole.id if result == :requested
    enqueue_pending_issue(@invoice)
    redirect_to @invoice, notice: t("flash.cfdi_invoices.#{result == :requested ? 'issue_requested' : 'issue_already_requested'}")
  rescue CfdiIssueOutbox::Error => error
    redirect_to @invoice, alert: error.message
  end

  def retry_issue
    @invoice = policy_scope(CfdiInvoice).find(params[:id])
    authorize @invoice, :retry_issue?
    issuer = params[:issuer]
    issuer = issuer.permit(*CfdiIssueOutbox::ISSUER_ENV.keys).to_h if issuer.is_a?(ActionController::Parameters)
    CfdiIssueOutbox.retry_rejected(invoice_id: @invoice.id, actor: current_user,
                                   lock_version: params[:lock_version], issuer: issuer)
    flash[:cfdi_issue_tracking] = @invoice.operations.where(kind: :issue).order(:attempt).last.id
    enqueue_pending_issue(@invoice)
    redirect_to @invoice, notice: t("flash.cfdi_invoices.issue_retry_requested")
  rescue CfdiIssueOutbox::Error => error
    redirect_to @invoice, alert: error.message
  end

  def request_cancel
    @invoice = policy_scope(CfdiInvoice).find(params[:id])
    authorize @invoice, :request_cancel?
    operation = CfdiCancelOutbox.request(
      invoice_id: @invoice.id,
      actor: current_user,
      lock_version: params[:lock_version],
      motive: params[:cancellation_motive],
      replacement_uuid: params[:replacement_uuid]
    )
    CfdiCancelOutbox.enqueue_now(operation.id)
    redirect_to @invoice, notice: t("flash.cfdi_invoices.cancel_requested")
  rescue CfdiCancelOutbox::Error => error
    redirect_to @invoice, alert: error.message
  end

  def reconcile_cancel
    @invoice = policy_scope(CfdiInvoice).find(params[:id])
    authorize @invoice, :reconcile_cancel?
    CfdiCancelReconcileJob.perform_later(@invoice.id)
    redirect_to @invoice, notice: t("flash.cfdi_invoices.cancel_reconcile_requested")
  end

  def sync_documents
    @invoice = policy_scope(CfdiInvoice).find(params[:id])
    authorize @invoice, :sync_documents?
    Facturador::InvoiceDocumentSync.call(invoice_id: @invoice.id, actor: current_user)
    redirect_to @invoice, notice: t("flash.cfdi_invoices.documents_synced")
  rescue Facturador::Client::Error, Facturador::InvoiceXmlSync::Error, Facturador::InvoiceXmlValidator::Error,
         Facturador::InvoicePdfSync::Error, ArgumentError => error
    redirect_to @invoice, alert: error.message
  end

  def documents
    invoice = policy_scope(CfdiInvoice).includes(:operations).find(params[:id])
    authorize invoice, :show?
    response.headers["Cache-Control"] = "no-store"
    render partial: "cfdi_invoices/documents", locals: { invoice: invoice }
  end

  def download
    @invoice = policy_scope(CfdiInvoice).find(params[:id])
    authorize @invoice, :download?
    attachment = { "xml" => @invoice.xml_file, "pdf" => @invoice.pdf_file }[params[:type].to_s]
    raise ActionController::BadRequest, t("cfdi_invoices.documents.invalid_type") unless attachment

    return redirect_to @invoice, alert: t("cfdi_invoices.documents.not_available") unless attachment.attached?

    send_data attachment.download, filename: attachment.filename.to_s,
              type: attachment.content_type, disposition: "attachment"
  end

  private

  def enqueue_pending_issue(invoice)
    operation = invoice.operations.find_by(kind: :issue, status: :pending)
    CfdiIssueOutbox.enqueue_now(operation.id) if operation
  end

  # Por omisión muestra solo las facturas del día; limpiar la fecha muestra todas.
  def filter_fields
    today = Date.current.iso8601
    [
      { name: "from_date", type: :date, label: t("cfdi_invoices.ui.filter_from_date"), default: today,
        apply: ->(scope, value) { cfdi_date_filter(scope, value, :from) } },
      { name: "to_date", type: :date, label: t("cfdi_invoices.ui.filter_to_date"), default: today,
        apply: ->(scope, value) { cfdi_date_filter(scope, value, :to) } },
      { name: "serie", type: :text, label: t("cfdi_invoices.ui.filter_serie"),
        apply: ->(scope, value) { scope.where(id: CfdiInvoiceOperation.where(kind: "issue").where("request_snapshot->>'serie' ILIKE ?", like(value)).select(:cfdi_invoice_id)) } },
      { name: "folio", type: :text, label: t("cfdi_invoices.ui.filter_folio"),
        apply: ->(scope, value) { scope.where(id: CfdiInvoiceOperation.where(kind: "issue", status: "succeeded").where("response_snapshot->>'folio' ILIKE ?", like(value)).select(:cfdi_invoice_id)) } },
      { name: "uuid", type: :text, label: t("cfdi_invoices.ui.filter_uuid"),
        apply: ->(scope, value) { scope.where("cfdi_invoices.uuid ILIKE ?", like(value)) } },
      { name: "legal_name", type: :text, label: t("cfdi_invoices.ui.filter_legal_name"),
        apply: ->(scope, value) { scope.where("cfdi_invoices.receiver_snapshot->>'legal_name' ILIKE ?", like(value)) } },
      { name: "rfc", type: :text, label: t("cfdi_invoices.ui.filter_rfc"),
        apply: ->(scope, value) { scope.where("cfdi_invoices.receiver_snapshot->>'rfc' ILIKE ?", like(value)) } }
    ]
  end

  # Las fechas vacías cuentan como el día actual; así el listado nunca se abre sin rango.
  def filter_value(field)
    return super unless field[:type] == :date

    params[field[:name]].to_s.strip.presence || field[:default]
  end

  def cfdi_date_filter(scope, value, direction)
    date = Date.iso8601(value)
    if direction == :from
      scope.where("cfdi_invoices.created_at >= ?", date.in_time_zone.beginning_of_day)
    else
      scope.where("cfdi_invoices.created_at <= ?", date.in_time_zone.end_of_day)
    end
  rescue Date::Error
    flash.now[:alert] = t("cfdi_invoices.ui.filter_invalid_date")
    scope.none
  end

  def authorize_edit
    if current_user.admin? && !policy(@invoice).update?
      authorize @invoice, :show?
      redirect_to @invoice, alert: t("cfdi_invoices.preparation.not_editable")
    else
      authorize @invoice, :update?
    end
  end

  def read_submission
    input = params.require(:cfdi_invoice)
    raise ActionController::ParameterMissing, :cfdi_invoice unless input.is_a?(ActionController::Parameters)

    @client_id = input[:client_id].to_s
    @lock_version = input[:lock_version].to_s
    @lines = parse_lines(input[:lines])
    raise CfdiInvoicePreparation::Error, t("cfdi_invoices.ui.invalid_client") unless Client.exists?(id: @client_id)
  end

  def load_options
    @clients = Client.order(:name, :id)
    @services = ServiceCatalogItem.active.order(:name, :id)
    @lines ||= []
    @line_services = ServiceCatalogItem.where(id: @lines.filter_map { |line| line[:service_catalog_item_id].presence })
                                       .index_by(&:id)
  end

  def parse_lines(value)
    return [] unless value.is_a?(ActionController::Parameters)

    value.values.map do |line|
      raise ArgumentError, t("cfdi_invoices.ui.invalid_values") unless line.is_a?(ActionController::Parameters)

      line.permit(:service_catalog_item_id, :description, :quantity, :unit_price)
          .to_h.symbolize_keys.reverse_merge(service_catalog_item_id: nil, description: nil, quantity: nil, unit_price: nil)
    end
  end
end
