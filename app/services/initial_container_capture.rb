class InitialContainerCapture
  def initialize(container:, user:, attributes:, status:, yard_slot_id:, source_date:)
    @container, @user, @attributes = container, user, attributes
    @status, @yard_slot_id, @source_date = status, yard_slot_id, source_date
  end

  def call
    Container.transaction do
      @container.lock! if @container.persisted?
      fail_capture!("already_operational") if operational_history?
      @container.assign_attributes(@attributes.except(:status))
      date = parse_date
      slot = find_slot
      fail_capture!("invalid_container_status") unless valid_status?(slot)
      validate_slot!(slot) if slot

      @container.current_yard_slot = slot
      @container.status = @status unless @container.with_master_bl?
      @container.save!
      transition_status!
      InitialInventorySnapshot.create!(record: @container, created_by: @user, source_date: date,
        details: { yard_slot_code: slot&.code, status: @container.status })
      if date && slot && !@container.with_master_bl?
        YardStorageStartOverride.create!(container: @container, created_by: @user, started_on: date,
          reason: I18n.t("initial_inventory.storage_reason"))
      end
      true
    end
  rescue ActiveRecord::RecordInvalid => error
    error.record.errors.full_messages.each { |message| @container.errors.add(:base, message) } unless error.record.equal?(@container)
    false
  rescue AASM::InvalidTransition
    @container.errors.add(:base, I18n.t("initial_inventory.invalid_container_status"))
    false
  end

  private

  def operational_history?
    return false if @container.new_record?

    @container.closed? || @container.current_yard_slot_id.present? ||
      InitialInventorySnapshot.exists?(record: @container) ||
      @container.movements.exists? || @container.movement_passes.exists? ||
      @container.assignments.exists? || @container.work_orders.exists? ||
      @container.movement_plans.exists? || @container.deconsolidation_record.present? ||
      @container.cargo_dispatch_instruction_containers.exists? ||
      CargoDispatchAllocation.joins(cargo_item: :cargo_manifest).where(cargo_manifests: { container_id: @container.id }).exists?
  end

  def parse_date
    return if @source_date.blank?

    date = Date.iso8601(@source_date)
    fail_capture!("invalid_date") if date > Time.zone.today
    date
  rescue Date::Error
    fail_capture!("invalid_date")
  end

  def find_slot
    return if @yard_slot_id.blank?

    YardSlot.enabled.joins(:yard_block).merge(YardBlock.enabled).find_by(id: @yard_slot_id) ||
      fail_capture!("invalid_yard_slot")
  end

  def valid_status?(slot)
    choices = @container.with_master_bl? ? %w[activo lleno vacio] : %w[lleno vacio]
    choices.include?(@status) && !(slot && @status == "activo")
  end

  def validate_slot!(slot)
    YardSlot.where(yard_block_id: slot.yard_block_id).order(:id).lock.pluck(:id)
    slot.reload
    fail_capture!("invalid_yard_slot") unless slot.enabled? && slot.yard_block.enabled?
    allowed = if slot.desycon?
      @container.with_master_bl?
    else
      GateMovementService.allowed_destination?(@container, slot)
    end
    footprint = GateMovementService.footprint_for(@container, slot)
    fail_capture!("invalid_yard_slot") unless allowed && footprint
    occupied = GateMovementService.occupied_positions(slot.yard_block_id)
    reserved = GateMovementService.reserved_positions(slot.yard_block_id)
    fail_capture!("invalid_yard_slot") unless GateMovementService.free_footprint?(footprint, occupied, reserved)
  end

  def transition_status!
    return unless @container.with_master_bl?
    return if @container.status == @status

    @container.llenar! if @container.activo? && %w[lleno vacio].include?(@status)
    @container.vaciar! if @container.lleno? && @status == "vacio"
    fail_capture!("invalid_container_status") unless @container.status == @status
  end

  def fail_capture!(key)
    @container.errors.add(:base, I18n.t("initial_inventory.#{key}"))
    raise ActiveRecord::RecordInvalid, @container
  end
end
