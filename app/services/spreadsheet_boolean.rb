module SpreadsheetBoolean
  TRUE_VALUES = %w[si yes true 1].freeze
  FALSE_VALUES = %w[no false 0].freeze

  def self.blank?(value)
    value.nil? || (value.is_a?(String) && value.strip.empty?)
  end

  def self.parse(value)
    return value == 1 if value.is_a?(Numeric) && [ 0, 1 ].include?(value)

    key = I18n.transliterate(value.to_s.strip.downcase)
    return true if TRUE_VALUES.include?(key)
    false if FALSE_VALUES.include?(key)
  end
end
