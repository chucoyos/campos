require "rails_helper"

RSpec.describe "Selector con búsqueda de ubicación", type: :system do
  include Warden::Test::Helpers

  before do
    driven_by :selenium, using: :headless_chrome, screen_size: [ 390, 844 ]
    login_as(create(:user, :admin), scope: :user)
  end

  after { page.driver.quit }

  it "limita las coincidencias a 6 y permite elegir con Enter" do
    block = create(:yard_block, bays: 20, rows: 1, levels: 1)
    (1..15).each { |bay| create(:yard_slot, yard_block: block, bay: bay, row: "A", level: 1) }
    target = YardSlot.enabled.order(:code).detect { |slot| slot.code.end_with?("-15-A-1") || slot.code.include?("15") }
    visit new_container_path(initial_inventory: "1")

    input = find("#initial_yard_slot_id")
    input.click
    expect(page).to have_css("[role='option']", count: 6)

    input.fill_in(with: target.code)
    expect(page).to have_css("[role='option']", text: target.code)
    input.send_keys(:enter)
    expect(find("#initial_yard_slot_id_value", visible: :all).value).to eq(target.id.to_s)
  end
end
