class GeneralCargoReceiptPassesController < ApplicationController
  def show
    @pass = GeneralCargoReceiptPass.find(params[:id])
    authorize @pass.general_cargo_receipt, :show?
    @pass = GeneralCargoReceiptService.expire_if_due!(pass: @pass, user: current_user)
    @gate_url = general_receipt_gate_pass_url(@pass.token) if @pass.usable?
    respond_to do |format|
      format.html
      format.pdf do
        return redirect_to general_cargo_receipt_pass_path(@pass), alert: t("general_receipts.errors.pass_unusable") unless @gate_url

        send_data GeneralCargoReceiptPassPdf.new(@pass, gate_url: @gate_url).render,
          filename: "pase-ingreso-#{@pass.id}.pdf", type: "application/pdf", disposition: "inline"
      end
    end
  end

  def cancel
    pass = GeneralCargoReceiptPass.find(params[:id])
    authorize pass.general_cargo_receipt, :cancel?
    GeneralCargoReceiptService.cancel!(pass: pass, user: current_user)
    redirect_to pass.general_cargo_receipt, notice: t("general_receipts.flash.cancelled")
  rescue GeneralCargoReceiptService::Error => error
    redirect_to pass.general_cargo_receipt, alert: error.message
  end
end
