require "rails_helper"

RSpec.describe "Emisión concurrente de pases de carga general" do
  before(:context) do
    @client = create(:client)
    @user = create(:user, :cliente, client: @client)
    @packaging = create(:cargo_packaging)
    @manifest = create(:cargo_manifest, client: @client)
    create(:cargo_item, cargo_manifest: @manifest, cargo_packaging: @packaging)
    @manifest.confirm_by!(@user)
  end

  after(:context) do
    receipt = GeneralCargoReceipt.find_by(cargo_manifest_id: @manifest.id)
    if receipt
      GeneralCargoReceiptEvent.where(general_cargo_receipt_id: receipt.id).delete_all
      GeneralCargoReceiptPass.where(general_cargo_receipt_id: receipt.id).delete_all
      receipt.destroy!
    end
    @manifest.reload.destroy!
    @packaging.destroy!
    @user.destroy!
    @client.destroy!
  end

  it "issues exactly one active pass when two requests arrive at once" do
    ready = Queue.new
    start = Queue.new
    workers = 2.times.map do
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection do
          ready << true
          start.pop
          GeneralCargoReceiptService.issue!(
            manifest: @manifest, user: @user,
            attributes: { operator_name: "Operador", plate: "ABC123", unit_type: "caja_seca" }
          )
          :issued
        rescue GeneralCargoReceiptService::Error
          :rejected
        end
      end
    end
    2.times { ready.pop }
    2.times { start << true }

    expect(workers.map(&:value)).to contain_exactly(:issued, :rejected)
    expect(GeneralCargoReceiptPass.where(general_cargo_receipt: @manifest.reload.general_cargo_receipt, status: "active").count).to eq(1)
  end
end
