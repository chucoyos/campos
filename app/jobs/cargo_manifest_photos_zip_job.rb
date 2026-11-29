class CargoManifestPhotosZipJob < ContainerPhotosZipJob
  def perform(manifest_id, section, user_id, url_options = {})
    @manifest = CargoManifest.find(manifest_id)
    raise ArgumentError, "Invalid photo section" unless Container::PHOTO_SECTIONS.include?(section)
    raise ArgumentError, "Manifest is not general cargo" unless @manifest.general_cargo?

    @section = section
    @stream = [ "cargo_manifest_photos_zip", @manifest.id, user_id, section ]
    ActiveStorage::Current.url_options = url_options.symbolize_keys.presence || { host: "localhost", port: 3000 }
    photos = @manifest.public_send(:"#{section}_photos_attachments").includes(:blob).order(:id).to_a
    return broadcast(:failed) if photos.empty?

    blob = build_zip(photos)
    ActiveStorage::PurgeJob.set(wait: LINK_TTL).perform_later(blob)
    return broadcast(:failed) unless @manifest.public_send(:"#{section}_photos_attachments").order(:id).pluck(:id) == photos.map(&:id)

    broadcast(:ready, url: blob.url(expires_in: LINK_TTL, disposition: :attachment, filename: blob.filename))
  rescue StandardError => e
    Rails.logger.error("CargoManifestPhotosZipJob: #{e.class}: #{e.message}")
    broadcast(:failed) if @stream
  end

  private

  def zip_filename(photos)
    @manifest.stage_photos_zip_name(@section, photos)
  end

  def broadcast(state, **locals)
    target = ActionView::RecordIdentifier.dom_id(@manifest, "zip_#{@section}")
    Turbo::StreamsChannel.broadcast_replace_to(
      *@stream, target: target, partial: "containers/zip_status",
      locals: { record: @manifest, target: target,
                zip_path: Rails.application.routes.url_helpers.zip_stage_photos_cargo_manifest_path(@manifest, section: @section),
                state: state, **locals }
    )
  end
end
