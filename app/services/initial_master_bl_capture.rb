class InitialMasterBlCapture
  def initialize(master_bl:, user:, attributes:, source_date:)
    @master_bl = master_bl
    @user = user
    @attributes = attributes
    @source_date = source_date
  end

  def call
    MasterBl.transaction do
      @master_bl.lock! if @master_bl.persisted?
      snapshot = @master_bl.initial_inventory_snapshot
      if snapshot.nil? && operational_history?
        @master_bl.errors.add(:base, I18n.t("initial_inventory.already_operational"))
        raise ActiveRecord::Rollback
      end

      date = @source_date.nil? && snapshot ? snapshot.source_date : parse_date
      raise ActiveRecord::Rollback if @master_bl.errors.any?

      @master_bl.assign_attributes(@attributes.merge(initial_registered_on: date))
      raise ActiveRecord::Rollback unless @master_bl.save

      snapshot ||= InitialInventorySnapshot.new(record: @master_bl)
      if snapshot.new_record? || snapshot.source_date != date
        snapshot.assign_attributes(created_by: @user, source_date: date)
      end
      if snapshot.changed? && !snapshot.save
        snapshot.errors.full_messages.each { |message| @master_bl.errors.add(:base, message) }
        raise ActiveRecord::Rollback
      end

      true
    end || false
  end

  private

  def parse_date
    return if @source_date.blank?

    Date.iso8601(@source_date)
  rescue Date::Error
    @master_bl.errors.add(:base, I18n.t("initial_inventory.invalid_date"))
    nil
  end

  def operational_history?
    return false if @master_bl.new_record?

    ids = @master_bl.containers.select(:id)
    ContainerMovement.where(container_id: ids).exists? ||
      MovementPass.where(container_id: ids).exists? ||
      ContainerAssignment.where(container_id: ids).exists? ||
      WorkOrder.where(container_id: ids).exists? ||
      MovementPlan.where(container_id: ids).exists? ||
      Deconsolidation.where(container_id: ids).exists? ||
      CargoDispatchInstructionContainer.where(container_id: ids).exists? ||
      CargoDispatchAllocation.joins(cargo_item: :cargo_manifest).where(cargo_manifests: { container_id: ids }).exists?
  end
end
