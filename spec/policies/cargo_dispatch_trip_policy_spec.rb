require "rails_helper"

RSpec.describe CargoDispatchTripPolicy do
  let(:client) { create(:client) }
  let(:owner) { create(:user, :cliente, client: client) }
  let(:carrier) { create(:carrier) }
  let(:transport) { create(:user, :transporte, carrier: carrier) }
  let(:admin) { create(:user, :admin) }
  let(:request_record) { CargoDispatchRequest.create!(client: client, requested_by: owner, destination: "Destino") }
  let(:trip) { request_record.trips.build(origin_type: "general", transport_mode: "assigned", carrier: carrier, created_by: admin, exit_evidence_enabled: true) }

  it "allows authorized users to view photos from load confirmation, but only administrators can manage them" do
    %w[loaded completed].each do |status|
      trip.status = status
      [ admin, owner, transport ].each { |user| expect(described_class.new(user, trip).exit_photos?).to be(true) }
      expect(described_class.new(admin, trip).manage_exit_photos?).to be(true)
      [ owner, transport ].each { |user| expect(described_class.new(user, trip).manage_exit_photos?).to be(false) }
      expect(described_class.new(create(:user, :cliente, client: create(:client)), trip).exit_photos?).to be(false)
    end
  end

  it "keeps photos unavailable before confirmation and for trips without evidence enabled" do
    %w[pending prepared in_yard cancelled].each do |status|
      trip.status = status
      expect(described_class.new(admin, trip).exit_photos?).to be(false)
      expect(described_class.new(admin, trip).manage_exit_photos?).to be(false)
    end
    trip.status = "loaded"
    trip.exit_evidence_enabled = false
    expect(described_class.new(admin, trip).exit_photos?).to be(false)
    expect(described_class.new(admin, trip).manage_exit_photos?).to be(false)
  end
end
