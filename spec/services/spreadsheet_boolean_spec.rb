require "spec_helper"
require "i18n"
require_relative "../../app/services/spreadsheet_boolean"

RSpec.describe SpreadsheetBoolean do
  around do |example|
    previous = I18n.enforce_available_locales
    I18n.enforce_available_locales = false
    example.run
  ensure
    I18n.enforce_available_locales = previous
  end

  it "recognizes localized and native boolean values" do
    [ "Sí", "SI", "yes", true, 1, 1.0 ].each { |value| expect(described_class.parse(value)).to be true }
    [ "No", "false", false, 0, 0.0 ].each { |value| expect(described_class.parse(value)).to be false }
  end

  it "distinguishes blank cells from false and invalid values" do
    expect(described_class.blank?(nil)).to be true
    expect(described_class.blank?("  ")).to be true
    expect(described_class.blank?(false)).to be false
    expect(described_class.parse("quizás")).to be_nil
    expect(described_class.parse("si.0")).to be_nil
  end
end
