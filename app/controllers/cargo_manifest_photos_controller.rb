class CargoManifestPhotosController < ApplicationController
  include ActiveStorage::SetCurrent

  class TooManyPhotos < StandardError; end

  before_action :load_manifest
  before_action :load_section

  def index
    authorize @manifest, :stage_photos?
    @photos = attachments.includes(:blob).order(:id)
  end

  def show
    authorize @manifest, :stage_photos?
    photo = attachments.includes(:blob).find(params[:photo_id])
    response.headers["X-Content-Type-Options"] = "nosniff"
    send_data photo.blob.download, type: photo.blob.content_type, disposition: "inline"
  end

  def create
    authorize @manifest, :manage_stage_photos?
    files = Array(params[:photos]).compact_blank
    return redirect_to @manifest, alert: t("flash.containers.photos_missing") if files.empty?
    raise TooManyPhotos if files.size > Container::MAX_PHOTOS_PER_UPLOAD

    files = files.map { |file| file.is_a?(String) ? ActiveStorage::Blob.find_signed!(file) : file }
    return redirect_to @manifest, alert: t("flash.containers.photos_invalid") unless files.all? { |file| valid_photo?(file) }

    @manifest.with_lock do
      authorize @manifest, :manage_stage_photos?
      raise ActiveRecord::RecordInvalid, @manifest unless @manifest.public_send(:"#{@section}_photos").attach(files)
    end
    redirect_to @manifest, notice: t("flash.containers.photos_uploaded", count: files.size)
  rescue TooManyPhotos
    redirect_to @manifest, alert: t("containers.photos.too_many", max: Container::MAX_PHOTOS_PER_UPLOAD)
  rescue ActiveSupport::MessageVerifier::InvalidSignature, ActiveRecord::RecordNotFound
    redirect_to @manifest, alert: t("flash.containers.photos_invalid")
  rescue ActiveRecord::RecordInvalid
    redirect_to @manifest, alert: @manifest.errors.full_messages.to_sentence
  end

  def destroy
    authorize @manifest, :manage_stage_photos?
    @manifest.with_lock do
      authorize @manifest, :manage_stage_photos?
      attachments.find(params[:photo_id]).purge_later
    end
    redirect_to @manifest, notice: t("flash.containers.photo_removed")
  end

  def destroy_all
    authorize @manifest, :manage_stage_photos?
    count = 0
    @manifest.with_lock do
      authorize @manifest, :manage_stage_photos?
      photos = attachments.to_a
      count = photos.size
      photos.each(&:purge_later)
    end
    redirect_to @manifest, notice: t("flash.containers.photos_removed", count: count)
  end

  def zip
    authorize @manifest, :stage_photos?
    return redirect_to @manifest, alert: t("flash.containers.photos_none") unless attachments.exists?

    CargoManifestPhotosZipJob.perform_later(@manifest.id, @section, current_user.id,
      { host: request.host, port: request.optional_port, protocol: request.protocol })
    render turbo_stream: turbo_stream.replace(
      helpers.dom_id(@manifest, "zip_#{@section}"), partial: "containers/zip_status",
      locals: { record: @manifest, target: helpers.dom_id(@manifest, "zip_#{@section}"),
                zip_path: zip_stage_photos_cargo_manifest_path(@manifest, section: @section), state: :working }
    )
  end

  private

  def load_manifest
    @manifest = policy_scope(CargoManifest).find(params[:id])
  end

  def load_section
    @section = params[:section].to_s
    raise ActiveRecord::RecordNotFound unless Container::PHOTO_SECTIONS.include?(@section)
  end

  def attachments
    @manifest.public_send(:"#{@section}_photos_attachments")
  end

  def valid_photo?(file)
    if file.is_a?(ActiveStorage::Blob)
      return false if file.byte_size > Container::PHOTO_MAX_SIZE || Container::PHOTO_CONTENT_TYPES.exclude?(file.content_type)

      file.open { |tempfile| Container::PHOTO_CONTENT_TYPES.include?(Marcel::MimeType.for(tempfile)) }
    elsif file.is_a?(ActionDispatch::Http::UploadedFile)
      file.size <= Container::PHOTO_MAX_SIZE && Container::PHOTO_CONTENT_TYPES.include?(Marcel::MimeType.for(file.tempfile))
    else
      false
    end
  end
end
