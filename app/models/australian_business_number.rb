class AustralianBusinessNumber
  WEIGHTS = [ 10, 1, 3, 5, 7, 9, 11, 13, 15, 17, 19 ].freeze

  def self.normalize(value)
    value.to_s.strip.gsub(/[\s-]/, "").presence
  end

  def self.valid?(value)
    digits = normalize(value)
    return false unless digits&.match?(/\A\d{11}\z/)

    values = digits.chars.map(&:to_i)
    values[0] -= 1
    values.zip(WEIGHTS).sum { |digit, weight| digit * weight } % 89 == 0
  end
end
