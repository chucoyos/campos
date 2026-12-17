class InitialCargoCapture
  def initialize(manifest:, user:)
    @manifest, @user = manifest, user
  end

  def start!
    @manifest.with_lock do
      fail_manifest!("already_operational") unless @manifest.draft? && !@manifest.initial_inventory? &&
        !@manifest.general_cargo_receipt && !CargoDispatchAllocation.joins(:cargo_item)
          .where(cargo_items: { cargo_manifest_id: @manifest.id }).exists? &&
        @manifest.cargo_items.where.not(status: "captured", warehouse_slot_id: nil).none? &&
        !CargoItemMovement.joins(:cargo_item).where(cargo_items: { cargo_manifest_id: @manifest.id }).exists?

      @manifest.update!(initial_inventory: true)
      InitialInventorySnapshot.create!(record: @manifest, created_by: @user)
    end
  end

  def stage_item!(item:, slot_id:, section:, source_date:)
    @manifest.with_lock(requires_new: true) do
      fail_item!(item, "already_operational") unless @manifest.draft? && @manifest.initial_inventory?
      slot = WarehouseSlot.enabled.find_by(id: slot_id)
      section = section.to_s.upcase
      fail_item!(item, "invalid_warehouse_slot") unless slot && WarehouseSlot::SECTIONS.include?(section)
      date = parse_date!(item, source_date)
      item.save!
      snapshot = InitialInventorySnapshot.find_or_initialize_by(record: item)
      snapshot.assign_attributes(created_by: @user, source_date: date,
        details: { slot_id: slot.id, slot_code: slot.code, section: section })
      snapshot.save!
    end
  rescue ActiveRecord::RecordInvalid => error
    error.record.errors.full_messages.each { |message| item.errors.add(:base, message) } unless error.record.equal?(item)
    false
  end

  def complete!
    @manifest.with_lock do
      fail_manifest!("already_operational") unless @manifest.draft? && @manifest.initial_inventory? &&
        @manifest.initial_inventory_completed_at.nil?
      items = @manifest.cargo_items.lock.to_a
      fail_manifest!("initial_items_required") if items.empty?
      snapshots = InitialInventorySnapshot.where(record_type: "CargoItem", record_id: items.map(&:id)).index_by(&:record_id)
      slot_ids = snapshots.values.filter_map { |snapshot| snapshot.details["slot_id"] }
      slots = WarehouseSlot.enabled.where(id: slot_ids).order(:id).lock.index_by(&:id)
      locations = items.map do |item|
        snapshot = snapshots[item.id]
        slot = slots[snapshot&.details&.fetch("slot_id", nil)]
        section = snapshot&.details&.fetch("section", nil)
        fail_manifest!("initial_locations_required") unless item.captured? && slot && WarehouseSlot::SECTIONS.include?(section)

        [ item, slot, section ]
      end
      ActiveRecord::Associations::Preloader.new(records: items, associations: %i[cargo_packaging warehouse_slot]).call
      @manifest.confirm_by!(@user)
      @manifest.update!(general_receipt_required: false, initial_inventory_completed_at: Time.current)
      locations.each do |item, slot, section|
        item.cargo_manifest = @manifest
        item.store_from_initial_inventory!(slot, section)
      end
    end
  end

  private

  def parse_date!(item, value)
    return if value.blank?

    date = Date.iso8601(value)
    fail_item!(item, "invalid_date") if date > Time.zone.today
    date
  rescue Date::Error
    fail_item!(item, "invalid_date")
  end

  def fail_item!(item, key)
    item.errors.add(:base, I18n.t("initial_inventory.#{key}"))
    raise ActiveRecord::RecordInvalid, item
  end

  def fail_manifest!(key)
    @manifest.errors.add(:base, I18n.t("initial_inventory.#{key}"))
    raise ActiveRecord::RecordInvalid, @manifest
  end
end
