require "rails_helper"

RSpec.describe MasterBlCargoConfirmation do
  self.use_transactional_tests = false

  it "locks the reviewed parents and items until the decision finishes" do
    unique = SecureRandom.hex(8)
    client = create(:client, name: "Confirmación concurrente #{unique}")
    user = create(:user, :admin, email: "#{unique}@example.com")
    master_bl = create(:master_bl, client: client, number: "CONCURRENT-#{unique}")
    container = create(:container, :with_master_bl, master_bl: master_bl)
    empty_container = create(:container, :with_master_bl, master_bl: master_bl)
    manifest = create(:cargo_manifest, client: client, container: container)
    packaging = create(:cargo_packaging, code: "bulk_#{unique}")
    item = create(:cargo_item, cargo_manifest: manifest, cargo_packaging: packaging)
    service = described_class.new(master_bl: master_bl, user: user)
    token = service.preview[:token]
    locked = Queue.new
    release = Queue.new
    allow(service).to receive(:valid_token?).and_wrap_original do |original, *args|
      locked << true
      release.pop
      original.call(*args)
    end
    worker = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection { service.call(token: token) }
    end
    Timeout.timeout(5) { locked.pop }

    operations = [
      -> { create(:container, :with_master_bl, master_bl: master_bl) },
      -> { create(:cargo_manifest, client: client, container: empty_container) },
      -> { CargoItem.where(id: item.id).update_all(description: "Cambio") },
      -> { CargoManifest.where(id: manifest.id).delete_all }
    ]
    operations.each do |operation|
      expect do
        ActiveRecord::Base.transaction(requires_new: true) do
          ActiveRecord::Base.connection.execute("SET LOCAL lock_timeout = '250ms'")
          operation.call
          raise ActiveRecord::Rollback
        end
      end.to raise_error(ActiveRecord::LockWaitTimeout)
    end

    release << true
    result = worker.value
    expect(result.errors.join).to include(empty_container.number)
    expect(manifest.reload).to be_draft
    expect(item.reload.description).to eq("Rollo de acero")

    second_manifest = create(:cargo_manifest, client: client, container: empty_container)
    create(:cargo_item, cargo_manifest: second_manifest, cargo_packaging: packaging)
    token = service.preview[:token]
    worker = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection { service.call(token: token) }
    end
    Timeout.timeout(5) { locked.pop }
    pid = Queue.new
    other_worker = Thread.new do
      ActiveRecord::Base.connection_pool.with_connection do |connection|
        pid << connection.select_value("SELECT pg_backend_pid()")
        described_class.new(master_bl: MasterBl.find(master_bl.id), user: User.find(user.id)).call(token: token)
      end
    end
    other_pid = Timeout.timeout(5) { pid.pop }
    Timeout.timeout(5) do
      sleep 0.02 until ActiveRecord::Base.connection.select_value("SELECT cardinality(pg_blocking_pids(#{Integer(other_pid)}))").positive?
    end
    release << true

    expect(worker.value.confirmed).to eq(2)
    expect(other_worker.value.errors).to include(I18n.t("master_bls.bulk_confirmation.stale"))
    expect(manifest.reload.events.count).to eq(1)
    expect(second_manifest.reload.events.count).to eq(1)
  ensure
    if worker&.alive?
      release << true
      worker.join
    end
    other_worker&.join
    second_manifest&.destroy!
    manifest&.destroy!
    container&.reload&.destroy!
    empty_container&.reload&.destroy!
    master_bl&.destroy!
    packaging&.destroy!
    user&.destroy!
    client&.destroy!
  end
end
