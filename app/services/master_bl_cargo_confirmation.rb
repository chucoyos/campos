require "digest"

class MasterBlCargoConfirmation
  Result = Struct.new(:confirmed, :excluded, :errors, keyword_init: true)
  Entry = Struct.new(:container, :manifest, :items, :category, keyword_init: true)

  class InvalidConfirmation < StandardError; end

  def initialize(master_bl:, user:)
    @master_bl = master_bl
    @user = user
  end

  def preview
    entries = load_entries
    { entries: entries, token: verifier.generate(fingerprint(entries)) }
  end

  def call(token:)
    count = 0
    excluded = []
    MasterBl.transaction do
      @master_bl.lock!
      raise Pundit::NotAuthorizedError unless Pundit.policy!(@user, @master_bl).confirm_cargo?

      entries = load_entries(lock: true)
      raise Pundit::NotAuthorizedError unless Pundit.policy!(@user, @master_bl).confirm_cargo?
      raise InvalidConfirmation, I18n.t("master_bls.bulk_confirmation.stale") unless valid_token?(token, entries)

      missing = entries.select { |entry| entry.category == :missing }
      empty = entries.select { |entry| entry.category == :empty }
      problems = []
      problems << I18n.t("master_bls.bulk_confirmation.missing_error", numbers: numbers(missing)) if missing.any?
      problems << I18n.t("master_bls.bulk_confirmation.empty_error", numbers: numbers(empty)) if empty.any?
      raise InvalidConfirmation, problems.join(" ") if problems.any?

      eligible = entries.select { |entry| entry.category == :ready }
      eligible.each do |entry|
        raise Pundit::NotAuthorizedError unless Pundit.policy!(@user, entry.manifest).confirm?
      end
      eligible.each do |entry|
        begin
          entry.manifest.confirm_by!(@user)
        rescue AASM::InvalidTransition, ActiveRecord::RecordInvalid => error
          raise InvalidConfirmation, I18n.t("master_bls.bulk_confirmation.failed", number: entry.container.number, message: error.message)
        end
      end
      count = eligible.size
      excluded = entries.select { |entry| entry.category == :initial }.map { |entry| entry.container.number }
    end
    Result.new(confirmed: count, excluded: excluded, errors: [])
  rescue InvalidConfirmation => error
    Result.new(confirmed: 0, excluded: [], errors: [ error.message ])
  rescue ActiveRecord::Deadlocked, ActiveRecord::LockWaitTimeout
    Result.new(confirmed: 0, excluded: [], errors: [ I18n.t("master_bls.bulk_confirmation.concurrent") ])
  end

  private

  def load_entries(lock: false)
    containers_scope = @master_bl.containers.order(:id)
    containers_scope = containers_scope.lock if lock
    containers = containers_scope.to_a
    manifests_scope = CargoManifest.where(container_id: containers.map(&:id)).order(:id)
    manifests_scope = manifests_scope.lock if lock
    manifests = manifests_scope.to_a.index_by(&:container_id)
    items_scope = CargoItem.where(cargo_manifest_id: manifests.values.map(&:id)).order(:id)
    items_scope = items_scope.lock if lock
    items = items_scope.pluck(:id, :cargo_manifest_id, :updated_at).group_by { |row| row[1] }

    containers.map do |container|
      manifest = manifests[container.id]
      lines = manifest ? items.fetch(manifest.id, []) : []
      category = if !manifest
        :missing
      elsif manifest.confirmed?
        :confirmed
      elsif manifest.initial_inventory?
        :initial
      elsif lines.empty?
        :empty
      else
        :ready
      end
      Entry.new(container: container, manifest: manifest, items: lines, category: category)
    end
  end

  def fingerprint(entries)
    payload = entries.map do |entry|
      [ entry.container.id, entry.container.number, entry.container.status, entry.manifest&.id,
        entry.manifest&.status, entry.manifest&.initial_inventory?, entry.manifest&.updated_at&.iso8601(6),
        entry.items.map { |id, _, updated_at| [ id, updated_at.iso8601(6) ] } ]
    end
    Digest::SHA256.hexdigest([ @master_bl.id, @user.id, payload ].to_json)
  end

  def verifier = Rails.application.message_verifier(:master_bl_cargo_confirmation)

  def valid_token?(token, entries)
    verifier.verified(token.to_s) == fingerprint(entries)
  end

  def numbers(entries) = entries.map { |entry| entry.container.number }.join(", ")
end
