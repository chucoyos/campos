require "rails_helper"

RSpec.describe MasterBl, type: :model do
  subject { build(:master_bl) }

  it { is_expected.to belong_to(:client) }
  it { is_expected.to have_many(:containers).dependent(:restrict_with_error) }
  it { is_expected.to validate_presence_of(:number) }
  it { is_expected.to validate_uniqueness_of(:number).ignoring_case_sensitivity }

  it "normalizes the number" do
    expect(build(:master_bl, number: "  cosu123 ").number).to eq("COSU123")
  end

  it "uses the historical date or local creation date when filtering and ordering" do
    Time.use_zone("America/Mexico_City") do
      before_midnight = create(:master_bl, created_at: Time.utc(2025, 1, 2, 5, 59))
      after_midnight = create(:master_bl, created_at: Time.utc(2025, 1, 2, 6, 0))
      historical = create(:master_bl, created_at: Time.utc(2025, 1, 3), initial_registered_on: Date.new(2024, 12, 31))
      date = described_class.registration_date_expression

      expect(described_class.order(date.asc).pluck(:id)).to eq([ historical.id, before_midnight.id, after_midnight.id ])
      expect(described_class.where(date.gteq(Date.new(2025, 1, 2))).pluck(:id)).to eq([ after_midnight.id ])
      expect(described_class.where(date.lteq(Date.new(2025, 1, 1))).pluck(:id)).to match_array([ historical.id, before_midnight.id ])
    end
  end

  it "prevents deleting a client that has master BLs" do
    master_bl = create(:master_bl)
    expect(master_bl.client.destroy).to be(false)
  end
end
