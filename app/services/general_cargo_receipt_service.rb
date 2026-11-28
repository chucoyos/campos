class GeneralCargoReceiptService
  class Error < StandardError; end

  def self.issue!(manifest:, user:, attributes:)
    CargoManifest.transaction do
      manifest = CargoManifest.lock.find(manifest.id)
      raise Error, I18n.t("general_receipts.errors.not_eligible") unless manifest.requires_general_receipt? && manifest.confirmed? && manifest.cargo_items.where.not(status: "captured").none?

      receipt = GeneralCargoReceipt.find_or_create_by!(cargo_manifest: manifest)
      receipt.lock!
      raise Error, I18n.t("general_receipts.errors.not_pending") unless receipt.pending?

      previous = receipt.passes.lock.find_by(status: "active")
      if previous&.overdue?
        previous.expire!
        receipt.events.create!(user: user, general_cargo_receipt_pass: previous, event: "pass_expired")
      end
      raise Error, I18n.t("general_receipts.errors.active_pass") if previous&.active?

      pass = receipt.passes.create!(attributes.merge(requested_by: user))
      receipt.events.create!(user: user, general_cargo_receipt_pass: pass, event: "pass_issued")
      pass
    end
  end

  def self.expire_if_due!(pass:, user:)
    with_receipt(pass.general_cargo_receipt) do |receipt|
      pass = receipt.passes.lock.find(pass.id)
      if pass.may_expire?
        pass.expire!
        receipt.events.create!(user: user, general_cargo_receipt_pass: pass, event: "pass_expired")
      end
      pass
    end
  end

  def self.cancel!(pass:, user:)
    with_receipt(pass.general_cargo_receipt) do |receipt|
      pass = receipt.passes.lock.find(pass.id)
      raise Error, I18n.t("general_receipts.errors.not_pending") unless receipt.pending? && pass.may_cancel?

      pass.cancel!
      receipt.events.create!(user: user, general_cargo_receipt_pass: pass, event: "pass_cancelled")
    end
  end

  def self.enter!(pass:, user:)
    with_receipt(pass.general_cargo_receipt) do |receipt|
      pass = receipt.passes.lock.find(pass.id)
      raise Error, I18n.t("general_receipts.errors.pass_unusable") unless pass.usable?
      next if pass.entered_at?
      raise Error, I18n.t("general_receipts.errors.not_pending") unless receipt.pending?

      pass.update!(entered_at: Time.current)
      receipt.arrive!
      receipt.events.create!(user: user, general_cargo_receipt_pass: pass, event: "entered")
    end
  end

  def self.scan_exit!(pass:, user:)
    with_receipt(pass.general_cargo_receipt) do |receipt|
      pass = receipt.passes.lock.find(pass.id)
      raise Error, I18n.t("general_receipts.errors.not_confirmed") unless pass.usable? && pass.entered_at? && receipt.confirmed?

      unless pass.exit_scanned_at?
        pass.update!(exit_scanned_at: Time.current)
        receipt.events.create!(user: user, general_cargo_receipt_pass: pass, event: "exit_scanned")
      end
    end
  end

  def self.exit!(pass:, user:)
    with_receipt(pass.general_cargo_receipt) do |receipt|
      pass = receipt.passes.lock.find(pass.id)
      next if pass.completed?
      unless pass.usable? && pass.entered_at? && pass.exit_scanned_at? && receipt.confirmed? &&
          !receipt.adjustment_pending? && receipt.discrepancies.open.none?
        raise Error, I18n.t("general_receipts.errors.not_confirmed")
      end

      receipt.finish!
      pass.complete!
      receipt.events.create!(user: user, general_cargo_receipt_pass: pass, event: "exited")
    end
  end

  def self.report!(receipt:, item:, user:, reason:)
    with_receipt(receipt) do |locked|
      raise Error, I18n.t("general_receipts.errors.not_in_yard") unless locked.in_yard?
      item = locked.cargo_manifest.cargo_items.lock.find(item.id)
      if !item.captured? || reason.blank? || locked.discrepancies.open.exists?(cargo_item_id: item.id)
        raise Error, I18n.t("general_receipts.errors.invalid_item")
      end

      discrepancy = locked.discrepancies.create!(cargo_item: item, reported_by: user, reason: reason)
      locked.events.create!(user: user, event: "discrepancy_reported",
        details: { item_id: item.id, discrepancy_id: discrepancy.id, reason: reason })
      locked.touch
    end
  end

  def self.confirm!(receipt:, user:)
    with_receipt(receipt) do |locked|
      raise Error, I18n.t("general_receipts.errors.not_ready") unless locked.in_yard? && locked.ready_to_confirm?

      locked.confirmed_by = user
      locked.confirmed_at = Time.current
      locked.confirm!
      locked.events.create!(user: user, event: "confirmed")
    end
  end

  def self.adjust!(receipt:, item_id:, attributes:, action:, user:)
    with_receipt(receipt) do |locked|
      unless locked.in_yard? && (locked.adjustment_pending? || locked.discrepancies.open.exists?)
        raise Error, I18n.t("general_receipts.errors.no_discrepancy")
      end

      item = item_id.present? ? locked.cargo_manifest.cargo_items.lock.find(item_id) : locked.cargo_manifest.cargo_items.new
      raise Error, I18n.t("general_receipts.errors.invalid_item") if item.persisted? && !item.captured?

      before = item.persisted? ? item.attributes.slice("id", "description", "quantity", "weight_kg", "cargo_packaging_id", "origin_identifier") : nil
      if action == :destroy
        raise Error, I18n.t("general_receipts.errors.invalid_item") unless item.persisted?
        item.destroy!
        after = nil
      else
        item.receipt_adjustment = true
        item.assign_attributes(attributes)
        item.save!
        after = item.attributes.slice("id", "description", "quantity", "weight_kg", "cargo_packaging_id", "origin_identifier")
      end
      locked.update!(adjustment_pending: true)
      locked.events.create!(user: user, event: "item_adjusted", details: { before: before, after: after })
    end
  end

  def self.confirm_adjustment!(receipt:, user:)
    with_receipt(receipt) do |locked|
      unless locked.in_yard? && (locked.adjustment_pending? || locked.discrepancies.open.exists?) && locked.cargo_manifest.cargo_items.exists?
        raise Error, I18n.t("general_receipts.errors.no_discrepancy")
      end

      locked.discrepancies.open.lock.each { |difference| difference.update!(resolved_at: Time.current, resolved_by: user) }
      locked.update!(adjustment_pending: false)
      locked.events.create!(user: user, event: "adjustment_confirmed")
    end
  end

  def self.with_receipt(receipt)
    CargoManifest.transaction do
      CargoManifest.lock.find(receipt.cargo_manifest_id)
      yield GeneralCargoReceipt.lock.find(receipt.id)
    end
  end
  private_class_method :with_receipt
end
