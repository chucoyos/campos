require "rails_helper"

RSpec.describe ClientFiscalProfilePolicy do
  subject { described_class.new(user, build_stubbed(:client_fiscal_profile)) }

  context "como administración" do
    let(:user) { build_stubbed(:user, :admin) }

    it { is_expected.to permit_actions(%i[show create update]) }
  end

  (User::ROLES - %w[admin]).each do |role|
    context "como #{role}" do
      let(:user) { build_stubbed(:user, role.to_sym) }

      it { is_expected.to forbid_actions(%i[show create update]) }
    end
  end
end
