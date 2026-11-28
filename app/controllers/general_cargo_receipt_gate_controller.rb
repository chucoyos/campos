class GeneralCargoReceiptGateController < ApplicationController
  before_action { authorize MovementPass, :gate? }

  def open
    pass = GeneralCargoReceiptPass.find_by(token: params[:token])
    return redirect_to gate_path, alert: t("gate.errors.pass_not_found") unless pass
    pass = GeneralCargoReceiptService.expire_if_due!(pass: pass, user: current_user)
    return redirect_to gate_path, alert: t("general_receipts.errors.pass_unusable") unless pass.usable?

    GeneralCargoReceiptService.scan_exit!(pass: pass, user: current_user) if pass.entered_at?
    redirect_to general_receipt_gate_path(pass)
  rescue GeneralCargoReceiptService::Error => error
    redirect_to gate_path, alert: error.message
  end

  def show
    @pass = GeneralCargoReceiptPass.includes(general_cargo_receipt: { cargo_manifest: :client }).find(params[:id])
    return redirect_to gate_path, alert: t("general_receipts.errors.pass_unusable") unless @pass.usable?
    return redirect_to gate_path, alert: t("gate.errors.scan_exit_qr") if @pass.entered_at? && !@pass.exit_scanned_at?

    @receipt = @pass.general_cargo_receipt
  end

  def complete
    pass = GeneralCargoReceiptPass.find(params[:id])
    if pass.entered_at?
      GeneralCargoReceiptService.exit!(pass: pass, user: current_user)
      redirect_to gate_path, notice: t("general_receipts.flash.exited")
    else
      GeneralCargoReceiptService.enter!(pass: pass, user: current_user)
      redirect_to gate_path, notice: t("general_receipts.flash.entered")
    end
  rescue GeneralCargoReceiptService::Error => error
    redirect_to gate_path, alert: error.message
  end
end
