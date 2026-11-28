class Receipt::DetailsParser
  DATE_PATTERN = /\b(\d{1,2})[\/.\-](\d{1,2})[\/.\-](\d{2}|\d{4})\b/
  AMOUNT_PATTERN = /\$?\s*(\d{1,3}(?:,\d{3})*|\d+)\.(\d{2})\b/
  TOTAL_LABEL = /\b(?:grand\s+total|total\s+(?:paid|due|amount)|amount\s+(?:paid|due)|total)\b/i
  GENERIC_HEADING = /\b(?:tax\s+invoice|receipt|eftpos|subtotal|total|gst|abn|card|visa|mastercard|thank\s+you|date|time)\b/i

  def self.call(text)
    lines = text.to_s.lines.map(&:strip).reject(&:blank?)
    { name: name_from(lines), date: date_from(lines), amount: amount_from(lines) }
  end

  def self.name_from(lines)
    lines.first(5).find do |line|
      line.length.between?(3, 80) && line.match?(/[[:alpha:]]/) &&
        !line.match?(GENERIC_HEADING) && !line.match?(DATE_PATTERN) &&
        !line.match?(AMOUNT_PATTERN) && !line.match?(/www\.|https?:|@/i)
    end
  end

  def self.date_from(lines)
    lines.first(30).each do |line|
      line.scan(DATE_PATTERN).each do |day, month, year|
        year = year.to_i + (year.to_i < 70 ? 2000 : 1900) if year.length == 2
        date = Date.new(year.to_i, month.to_i, day.to_i) rescue nil
        return date if date && date >= Date.new(2000, 1, 1) && date <= Date.current + 1.year
      end
    end
    nil
  end

  def self.amount_from(lines)
    candidates = lines.filter_map do |line|
      next unless line.match?(TOTAL_LABEL)
      next if line.match?(/\bsubtotal\b/i)

      value = line.scan(AMOUNT_PATTERN).last
      BigDecimal("#{value[0].delete(',')}.#{value[1]}") if value
    end
    candidates.last
  end
  private_class_method :name_from, :date_from, :amount_from
end
