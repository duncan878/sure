class Receipt::DetailsParser
  DATE_PATTERN = /\b(\d{1,2})[\/.\-](\d{1,2})[\/.\-](\d{2}|\d{4})\b/
  ISO_DATE_PATTERN = /\b(20\d{2})[\/.\-](\d{1,2})[\/.\-](\d{1,2})\b/
  NAMED_DATE_PATTERN = /\b(\d{1,2})\s+([a-z]{3,9})[.,]?\s+(\d{2}|\d{4})\b/i
  AMOUNT_PATTERN = /\$?\s*(\d{1,3}(?:,\d{3})*|\d+)\.(\d{2})\b/
  STANDALONE_AMOUNT_PATTERN = /\A\$?\s*(\d{1,3}(?:,\d{3})*|\d+)\.(\d{2})\s*\z/
  TOTAL_LABEL = /\b(?:grand\s+total|total\s+(?:paid|due|amount)|amount\s+(?:paid|due)|total)\b/i
  NON_PAYMENT_TOTAL_LABEL = /\bsubtotal\b|\btotal\s+(?:gst|tax|discount|savings|items)\b|\b(?:gst|tax)\s+total\b|\bgst\s+included\s+in\s+the\s+total\b/i
  GENERIC_HEADING = /\b(?:tax\s+invoice|receipt|eftpos|subtotal|total|gst|abn|card|visa|mastercard|thank\s+you|date|time)\b/i

  def self.call(text)
    lines = text.to_s.lines.map(&:strip).reject(&:blank?)
    amount = amount_from(lines)
    date = date_from(lines)
    { name: (name_from(lines) if date || amount), date:, amount:, gst: gst_from(lines, total: amount),
      supplier_abn: supplier_abn_from(lines) }
  end

  def self.gst_from_totals_text(text, total:)
    return unless total&.positive?

    lines = text.to_s.lines.map(&:strip).reject(&:blank?)
    direct = gst_from(lines, total:)
    return direct if direct

    label_index = lines.rindex { |line| line.match?(/\bgst\s+included\s+in\s+the\s+total\b/i) }
    return unless label_index

    amounts = (lines[(label_index + 1)..(label_index + 12)] || []).each_with_index.filter_map do |line, index|
      value = line.match(STANDALONE_AMOUNT_PATTERN)
      [ index, BigDecimal("#{value[1].delete(',')}.#{value[2]}") ] if value
    end
    total_positions = amounts.filter_map { |index, value| index if value == total }
    total_positions.each_cons(2) do |first, last|
      between = amounts.filter_map { |index, value| value if index > first && index < last && value.positive? && value < total }
      return between.first if between.one?
    end
    nil
  end

  def self.name_from(lines)
    return "Bunnings Warehouse" if lines.first&.match?(/\A[bs]unning[es]\z/i) && lines.second&.match?(/\Awarehouse\z/i)

    lines.first(5).find do |line|
      line.length.between?(3, 80) && line.match?(/[[:alpha:]]/) &&
        !line.match?(GENERIC_HEADING) && !line.match?(DATE_PATTERN) &&
        !line.match?(ISO_DATE_PATTERN) && !line.match?(NAMED_DATE_PATTERN) &&
        !line.match?(AMOUNT_PATTERN) && !line.match?(/www\.|https?:|@/i)
    end
  end

  def self.supplier_abn_from(lines)
    lines.first(50).each do |line|
      candidate = line[/\bABN\b\s*[:#]?\s*((?:\d[\s-]?){10}\d)(?!\d)/i, 1]
      return AustralianBusinessNumber.normalize(candidate) if AustralianBusinessNumber.valid?(candidate)
    end
    nil
  end

  def self.date_from(lines)
    lines.first(30).each do |line|
      line.scan(ISO_DATE_PATTERN).each do |year, month, day|
        date = valid_date(day, month, year)
        return date if date
      end
      line.scan(DATE_PATTERN).each do |day, month, year|
        date = valid_date(day, month, year)
        return date if date
      end
      line.scan(NAMED_DATE_PATTERN).each do |day, month_name, year|
        month = Date::MONTHNAMES.index { |name| name&.casecmp?(month_name) }
        month ||= Date::ABBR_MONTHNAMES.index { |name| name&.casecmp?(month_name) }
        date = valid_date(day, month, year) if month
        return date if date
      end
    end
    nil
  end

  def self.valid_date(day, month, year)
    year = year.to_i + (year.to_i < 70 ? 2000 : 1900) if year.length == 2
    date = Date.new(year.to_i, month.to_i, day.to_i)
    date if date >= Date.new(2000, 1, 1) && date <= Date.current + 1.year
  rescue Date::Error
    nil
  end

  def self.amount_from(lines)
    candidates = lines.each_with_index.filter_map do |line, index|
      next unless line.match?(TOTAL_LABEL)
      next if line.match?(NON_PAYMENT_TOTAL_LABEL)

      value = line.scan(AMOUNT_PATTERN).last
      value ? BigDecimal("#{value[0].delete(',')}.#{value[1]}") : amount_below_total_label(lines, index)
    end
    candidates.last
  end

  def self.amount_below_total_label(lines, index)
    following = lines[(index + 1)..(index + 6)] || []
    values = following.filter_map do |candidate|
      value = candidate.match(STANDALONE_AMOUNT_PATTERN)
      BigDecimal("#{value[1].delete(',')}.#{value[2]}") if value
    end
    return values.first if following.first&.match?(STANDALONE_AMOUNT_PATTERN)

    repeated = values.tally.select { |_amount, count| count >= 2 }
    repeated.max_by { |_amount, count| count }&.first
  end

  def self.gst_from(lines, total:)
    candidates = lines.filter_map do |line|
      next unless line.match?(/\bgst\b/i)
      next if line.match?(/\bgst[- ]free\b|\b(?:includes?|including)\s+gst\b/i)

      value = line.gsub(/\d+(?:\.\d+)?\s*%/, "").scan(AMOUNT_PATTERN).last
      amount = BigDecimal("#{value[0].delete(',')}.#{value[1]}") if value
      amount if amount && (!line.match?(/\bgst\s+included\b/i) || amount != total)
    end
    amount = candidates.last
    amount if amount && (!total || amount <= total)
  end
  private_class_method :name_from, :supplier_abn_from, :date_from, :valid_date, :amount_from, :amount_below_total_label, :gst_from
end
