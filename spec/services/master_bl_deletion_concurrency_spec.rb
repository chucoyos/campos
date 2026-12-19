require "rails_helper"

RSpec.describe MasterBlDeletion do
  self.use_transactional_tests = false

  it "locks reviewed records against concurrent container, cargo and operational changes" do
    unique = SecureRandom.hex(8)
    client = create(:client, name: "Eliminación concurrente #{unique}")
    user = create(:user, :admin, email: "#{unique}@example.com")
    master_bl = create(:master_bl, client: client, number: "DELETE-#{unique}")
    container = create(:container, :with_master_bl, master_bl: master_bl)
    manifest = create(:cargo_manifest, client: client, container: container)
    packaging = create(:cargo_packaging, code: "delete_#{unique}")
    item = create(:cargo_item, cargo_manifest: manifest, cargo_packaging: packaging)
    carrier = create(:carrier, name: "Transportista #{unique}")
    service = described_class.new(master_bl: master_bl, user: user)
    token = service.preview.token
    locked = Queue.new
    release = Queue.new
    allow(service).to receive(:fingerprint).and_wrap_original do |original, *args|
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
      -> { create(:cargo_item, cargo_manifest: manifest, cargo_packaging: packaging) },
      -> { CargoItem.where(id: item.id).update_all(description: "Cambio") },
      -> { create(:container_assignment, container: container, carrier: carrier) }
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
    expect(worker.value.errors).to be_empty
    expect(MasterBl.exists?(master_bl.id)).to be false
    expect(CargoItem.exists?(item.id)).to be false
  ensure
    if worker&.alive?
      release << true
      worker.join
    end
    CargoManifest.find_by(id: manifest&.id)&.destroy!
    Container.find_by(id: container&.id)&.destroy!
    MasterBl.find_by(id: master_bl&.id)&.destroy!
    packaging&.destroy!
    carrier&.destroy!
    user&.destroy!
    client&.destroy!
  end
end
