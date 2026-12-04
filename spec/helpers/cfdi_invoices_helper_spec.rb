require "rails_helper"

RSpec.describe CfdiInvoicesHelper, type: :helper do
  let(:operation_class) { Struct.new(:error_message, :response_snapshot) }
  let(:rejected_message) { I18n.t("cfdi_invoices.issue.provider_rejected") }

  it "muestra los errores del proveedor con código y mensaje en lugar del mensaje genérico" do
    errores = [ { "codigo" => "FAC100", "mensaje" => "El campo [serie], no puede estar vacío.", "enlaceAyuda" => nil } ].to_json
    operation = operation_class.new(rejected_message, { "esValido" => false, "errores" => errores })

    expect(helper.cfdi_operation_error(operation)).to eq([ "FAC100: El campo [serie], no puede estar vacío." ])
  end

  it "conserva el mensaje genérico cuando el proveedor no envía errores" do
    operation = operation_class.new(rejected_message, { "esValido" => false, "errores" => nil })

    expect(helper.cfdi_operation_error(operation)).to eq(rejected_message)
  end

  it "no falla con errores que no son JSON válido" do
    operation = operation_class.new(rejected_message, { "errores" => "no es json" })

    expect(helper.cfdi_operation_error(operation)).to eq(rejected_message)
  end

  it "no muestra errores de emisión anteriores cuando la factura ya está emitida" do
    operation = Struct.new(:kind, :status, :attempt, :error_message, :response_snapshot) do
      def kind_issue? = kind == "issue"
      def kind_email? = kind == "email"
      def status_failed? = status == "failed"
      def status_uncertain? = status == "uncertain"
    end
    failed_issue = operation.new("issue", "failed", 1, I18n.t("cfdi_invoices.issue.provider_rejected"),
                                 { "errores" => [ { "codigo" => "FAC112", "mensaje" => "La serie especificada no existe" } ].to_json })
    failed_email = operation.new("email", "failed", 1, I18n.t("cfdi_invoices.email.disabled"), {})
    invoice = Struct.new(:operations) do
      def status_issued? = true
    end.new([ failed_issue, failed_email ])

    expect(helper.cfdi_current_errors(invoice)).to eq([ I18n.t("cfdi_invoices.email.disabled") ])
  end

  it "muestra la serie y la descripción de Facturador en el payload" do
    operation = Struct.new(:request_snapshot).new({ "serie" => "MZ", "descripcionFacturador" => "Factura", "secreto" => "x" })

    snapshot = helper.cfdi_request_snapshot(operation)

    expect(snapshot).to include("serie" => "MZ", "descripcionFacturador" => "Factura")
    expect(snapshot).not_to have_key("secreto")
  end

  describe "#cfdi_heading" do
    let(:issue_operation) do
      double(attempt: 1, kind_issue?: true, kind_email?: false, status_succeeded?: true,
             request_snapshot: { "serie" => "MZ" }, response_snapshot: { "folio" => "52" })
    end

    def heading_for(operations)
      helper.cfdi_heading(double(id: 7, operations: operations))
    end

    it "muestra serie y folio cuando ambos existen" do
      expect(heading_for([ issue_operation ])).to eq("MZ 52")
    end

    it "recurre a la serie o al id interno cuando falta el folio" do
      without_folio = double(attempt: 1, kind_issue?: true, kind_email?: false, status_succeeded?: false,
                             request_snapshot: { "serie" => "MZ" }, response_snapshot: nil)
      expect(heading_for([ without_folio ])).to eq("MZ")
      expect(heading_for([])).to eq("#7")
    end
  end
end
