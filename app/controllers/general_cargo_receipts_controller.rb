class GeneralCargoReceiptsController < ApplicationController
  before_action :load_receipt, except: :create

  def create
    manifest = policy_scope(CargoManifest).find(params[:id])
    receipt = GeneralCargoReceipt.new(cargo_manifest: manifest)
    authorize receipt, :issue?
    pass = GeneralCargoReceiptService.issue!(manifest: manifest, user: current_user, attributes: pass_params)
    redirect_to general_cargo_receipt_pass_path(pass), notice: t("general_receipts.flash.issued")
  rescue GeneralCargoReceiptService::Error, ActiveRecord::RecordInvalid => error
    redirect_to cargo_manifest_path(manifest), alert: error.message
  end

  def show
    authorize @receipt
    @items = @receipt.cargo_manifest.cargo_items.includes(:cargo_packaging).order(:id).to_a
    ActiveRecord::Associations::Preloader.new(records: @items.select(&:stored?), associations: :warehouse_slot).call
    @discrepancies = @receipt.discrepancies.open.includes(:cargo_item)
    @packagings = CargoPackaging.active.order(:name)
    @events = @receipt.events.includes(:user).order(created_at: :desc, id: :desc) if current_user.admin?
  end

  def issue_pass
    authorize @receipt, :issue?
    pass = GeneralCargoReceiptService.issue!(manifest: @receipt.cargo_manifest, user: current_user, attributes: pass_params)
    redirect_to general_cargo_receipt_pass_path(pass), notice: t("general_receipts.flash.issued")
  rescue GeneralCargoReceiptService::Error, ActiveRecord::RecordInvalid => error
    redirect_to @receipt, alert: error.message
  end

  def report_discrepancy
    authorize @receipt, :report?
    item = @receipt.cargo_manifest.cargo_items.find(params[:item_id])
    GeneralCargoReceiptService.report!(receipt: @receipt, item: item, user: current_user, reason: params[:reason].to_s.strip)
    redirect_to forklift_path, notice: t("general_receipts.flash.reported")
  rescue GeneralCargoReceiptService::Error, ActiveRecord::RecordInvalid => error
    redirect_to forklift_path, alert: error.message
  end

  def adjust_item
    authorize @receipt, :adjust?
    GeneralCargoReceiptService.adjust!(receipt: @receipt, item_id: params[:item_id], attributes: item_params, action: :save, user: current_user)
    redirect_to @receipt, notice: t("general_receipts.flash.adjusted")
  rescue GeneralCargoReceiptService::Error, ActiveRecord::RecordInvalid => error
    redirect_to @receipt, alert: error.message
  end

  def remove_item
    authorize @receipt, :adjust?
    GeneralCargoReceiptService.adjust!(receipt: @receipt, item_id: params[:item_id], attributes: {}, action: :destroy, user: current_user)
    redirect_to @receipt, notice: t("general_receipts.flash.adjusted")
  rescue GeneralCargoReceiptService::Error, ActiveRecord::RecordInvalid => error
    redirect_to @receipt, alert: error.message
  end

  def confirm_adjustment
    authorize @receipt, :adjust?
    GeneralCargoReceiptService.confirm_adjustment!(receipt: @receipt, user: current_user)
    redirect_to @receipt, notice: t("general_receipts.flash.adjustment_confirmed")
  rescue GeneralCargoReceiptService::Error => error
    redirect_to @receipt, alert: error.message
  end

  def confirm
    authorize @receipt, :confirm?
    GeneralCargoReceiptService.confirm!(receipt: @receipt, user: current_user)
    redirect_to @receipt, notice: t("general_receipts.flash.confirmed")
  rescue GeneralCargoReceiptService::Error => error
    redirect_to @receipt, alert: error.message
  end

  def upload_photos
    authorize @receipt, :gate?
    stage = photo_stage
    files = Array(params[:photos]).compact_blank
    raise GeneralCargoReceiptService::Error, t("gate.errors.photos_missing") if files.empty?
    if files.any? { |file| !file.is_a?(ActionDispatch::Http::UploadedFile) || file.size > Container::PHOTO_MAX_SIZE || Container::PHOTO_CONTENT_TYPES.exclude?(Marcel::MimeType.for(file.tempfile)) }
      raise GeneralCargoReceiptService::Error, t("gate.errors.photos_invalid")
    end
    pass = with_photo_stage(stage) do |receipt, active_pass|
      attachments = receipt.public_send("#{stage}_photos")
      if attachments.count + files.size > Container::MAX_PHOTOS_PER_UPLOAD
        raise GeneralCargoReceiptService::Error, t("gate.errors.photos_too_many", max: Container::MAX_PHOTOS_PER_UPLOAD)
      end
      attachments.attach(files)
      receipt.events.create!(user: current_user, general_cargo_receipt_pass: active_pass, event: "photos_added",
        details: { stage: stage, count: files.size })
    end
    redirect_to general_receipt_gate_path(pass), notice: t("flash.gate.photos_uploaded", count: files.size)
  rescue GeneralCargoReceiptService::Error => error
    redirect_back_or_to gate_path, alert: error.message
  end

  def photo
    authorize @receipt, :show?
    attachment = @receipt.entry_photos_attachments.or(@receipt.exit_photos_attachments).includes(:blob).find(params[:photo_id])
    response.headers["X-Content-Type-Options"] = "nosniff"
    send_data attachment.blob.download, type: attachment.blob.content_type, disposition: "inline"
  end

  def remove_photo
    authorize @receipt, :gate?
    stage = photo_stage
    pass = with_photo_stage(stage) do |receipt, active_pass|
      attachment = receipt.public_send("#{stage}_photos_attachments").find(params[:photo_id])
      receipt.events.create!(user: current_user, general_cargo_receipt_pass: active_pass, event: "photo_removed",
        details: { stage: stage, blob_id: attachment.blob_id })
      attachment.purge_later
    end
    redirect_to general_receipt_gate_path(pass), notice: t("flash.gate.photo_removed")
  rescue GeneralCargoReceiptService::Error => error
    redirect_to gate_path, alert: error.message
  end

  private

  def load_receipt
    @receipt = GeneralCargoReceipt.find(params[:id])
  end

  def pass_params
    params.require(:general_cargo_receipt_pass).permit(:operator_name, :plate, :economic_number, :unit_type)
  end

  def item_params
    params.require(:cargo_item).permit(:cargo_packaging_id, :description, :quantity, :weight_kg, :origin_identifier, :generate_qr)
  end

  def photo_stage
    params[:stage].to_s.in?(%w[entry exit]) ? params[:stage] : raise(ActiveRecord::RecordNotFound)
  end

  def with_photo_stage(stage)
    CargoManifest.transaction do
      CargoManifest.lock.find(@receipt.cargo_manifest_id)
      receipt = GeneralCargoReceipt.lock.find(@receipt.id)
      pass = receipt.passes.lock.find_by(status: "active")
      valid = pass&.usable? && (stage == "entry" ? !pass.entered_at? : pass.entered_at? && pass.exit_scanned_at? && receipt.confirmed?)
      raise GeneralCargoReceiptService::Error, t("general_receipts.errors.pass_unusable") unless valid

      yield receipt, pass
      pass
    end
  end
end
