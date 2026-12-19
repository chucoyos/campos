require "digest"

class MasterBlDeletion
  Review = Struct.new(:containers, :manifests, :items, :events, :snapshots, :attachments, :blockers, :token, keyword_init: true)
  Result = Struct.new(:errors, keyword_init: true)

  CONTAINER_REFERENCES = {
    assignments: ContainerAssignment,
    dispatch_preferences: CargoDispatchInstructionContainer,
    dispatch_instructions: CargoDispatchInstruction,
    passes: MovementPass,
    movements: ContainerMovement,
    charges: YardServiceCharge,
    storage_overrides: YardStorageStartOverride,
    work_orders: WorkOrder,
    rehandling_requests: RehandlingRequest,
    movement_plans: MovementPlan,
    deconsolidations: Deconsolidation
  }.freeze

  class Rejected < StandardError; end

  def initialize(master_bl:, user:)
    @master_bl = master_bl
    @user = user
  end

  def preview
    review = load_review
    review.token = verifier.generate(fingerprint(review))
    review
  end

  def call(token:)
    MasterBl.transaction(requires_new: true) do
      @master_bl.lock!
      raise Pundit::NotAuthorizedError unless Pundit.policy!(@user, @master_bl).destroy?

      review = load_review(lock: true)
      raise Rejected, I18n.t("master_bls.deletion.stale") unless verifier.verified(token.to_s) == fingerprint(review)
      raise Rejected, review.blockers.join(" ") if review.blockers.any?

      ActiveRecord::Associations::Preloader.new(records: review.manifests, associations: %i[
        cargo_items opening_photos_attachments deconsolidation_photos_attachments empty_photos_attachments
      ]).call
      review.manifests.each(&:destroy!)
      preload_containers(review.containers)
      review.containers.each(&:destroy!)
      @master_bl.destroy!
    end
    Result.new(errors: [])
  rescue Rejected => error
    Result.new(errors: [ error.message ])
  rescue ActiveRecord::RecordNotDestroyed => error
    details = error.record.errors.full_messages.to_sentence.presence || I18n.t("master_bls.deletion.failed_without_details")
    Result.new(errors: [ I18n.t("master_bls.deletion.failed", details: details) ])
  rescue ActiveRecord::InvalidForeignKey => error
    Rails.logger.warn("No se pudo eliminar el MBL #{@master_bl.id}: #{error.message}")
    Result.new(errors: [ I18n.t("master_bls.deletion.references_changed") ])
  rescue ActiveRecord::Deadlocked, ActiveRecord::LockWaitTimeout
    Result.new(errors: [ I18n.t("master_bls.deletion.concurrent") ])
  end

  private

  def load_review(lock: false)
    containers = ordered(@master_bl.containers, lock)
    manifests = ordered(CargoManifest.where(container_id: containers.map(&:id)), lock)
    items = ordered(CargoItem.where(cargo_manifest_id: manifests.map(&:id)), lock)
    events = ordered(CargoManifestEvent.where(cargo_manifest_id: manifests.map(&:id)), lock)
    snapshots = ordered(InitialInventorySnapshot.where(record_type: "MasterBl", record_id: @master_bl.id)
      .or(InitialInventorySnapshot.where(record_type: "Container", record_id: containers.map(&:id)))
      .or(InitialInventorySnapshot.where(record_type: "CargoManifest", record_id: manifests.map(&:id)))
      .or(InitialInventorySnapshot.where(record_type: "CargoItem", record_id: items.map(&:id))), lock)
    attachments = ordered(ActiveStorage::Attachment.where(record_type: "MasterBl", record_id: @master_bl.id)
      .or(ActiveStorage::Attachment.where(record_type: "Container", record_id: containers.map(&:id)))
      .or(ActiveStorage::Attachment.where(record_type: "CargoManifest", record_id: manifests.map(&:id))), lock)

    Review.new(containers: containers, manifests: manifests, items: items, events: events,
      snapshots: snapshots, attachments: attachments, blockers: blockers(containers, manifests, items))
  end

  def ordered(scope, lock)
    scope = scope.order(:id)
    scope = scope.lock if lock
    scope.to_a
  end

  def preload_containers(containers)
    ActiveRecord::Associations::Preloader.new(records: containers, associations: [
      :assignments, :cargo_dispatch_instruction_containers,
      :movement_passes, :movements, :yard_service_charges, :work_orders,
      :rehandling_requests, :movement_plans,
      :opening_photos_attachments, :deconsolidation_photos_attachments, :empty_photos_attachments
    ]).call
  end

  def blockers(containers, manifests, items)
    errors = []
    numbers = containers.index_by(&:id).transform_values(&:number)
    invalid = containers.reject { |container| container.activo? && !container.closed? && container.current_yard_slot_id.nil? }
    errors << I18n.t("master_bls.deletion.invalid_containers", numbers: invalid.map(&:number).join(", ")) if invalid.any?

    CONTAINER_REFERENCES.each do |key, model|
      ids = model.where(container_id: numbers.keys).distinct.pluck(:container_id)
      next if ids.empty?

      errors << I18n.t("master_bls.deletion.container_reference", type: I18n.t("master_bls.deletion.references.#{key}"),
        numbers: ids.sort.map { |id| numbers.fetch(id) }.join(", "))
    end

    initial_manifest_ids = manifests.select(&:initial_inventory?).map(&:id)
    operational_items = items.any? do |item|
      !initial_manifest_ids.include?(item.cargo_manifest_id) && (!item.captured? || item.warehouse_slot_id.present?)
    end
    if operational_items || CargoItemMovement.where(cargo_item_id: items.map(&:id)).exists? ||
        CargoDispatchAllocation.where(cargo_item_id: items.map(&:id)).exists? ||
        GeneralCargoReceipt.where(cargo_manifest_id: manifests.map(&:id)).exists?
      errors << I18n.t("master_bls.deletion.cargo_history")
    end
    errors << I18n.t("master_bls.deletion.schedules") if WorkSchedule.where(master_bl_id: @master_bl.id).exists?
    errors << I18n.t("master_bls.deletion.sections") if YardAreaSection.where(master_bl_id: @master_bl.id).exists?
    errors
  end

  def fingerprint(review)
    records = [ @master_bl ] + review.containers + review.manifests + review.items + review.events + review.snapshots + review.attachments
    Digest::SHA256.hexdigest([ @user.id, records.map(&:attributes), review.blockers ].to_json)
  end

  def verifier = Rails.application.message_verifier(:master_bl_deletion)
end
