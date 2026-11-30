class Receipt::PropertyOwnershipSplit
  Share = Data.define(:entity, :share_bps, :gross_amount_aud) do
    def share_percent
      BigDecimal(share_bps.to_s) / 100
    end
  end

  Result = Data.define(:status, :date, :shares, :total_share_bps) do
    def ready?
      status == :ready
    end

    def total_share_percent
      BigDecimal(total_share_bps.to_s) / 100
    end
  end

  def self.call(receipt, periods:)
    date = receipt.purchased_on
    return result(:missing_date) unless date

    active_periods = periods.select do |period|
      period.family_id == receipt.family_id &&
        period.property_account_id == receipt.property_account_id && period.covers?(date)
    end
    return result(:missing_shares, date:) if active_periods.empty?

    total_share_bps = active_periods.sum(&:share_bps)
    shares = active_periods.sort_by { |period| [ period.financial_entity.name.downcase, period.financial_entity_id ] }
      .map { |period| Share.new(entity: period.financial_entity, share_bps: period.share_bps, gross_amount_aud: nil) }
    return result(:incomplete_shares, date:, shares:, total_share_bps:) if total_share_bps < 10_000
    return result(:invalid_shares, date:, shares:, total_share_bps:) if total_share_bps > 10_000

    return result(:missing_amount, date:, shares:, total_share_bps:) unless receipt.recorded_amount
    return result(:non_aud_amount, date:, shares:, total_share_bps:) unless receipt.amount_currency == "AUD"

    total_cents = (receipt.recorded_amount * 100).round(0, BigDecimal::ROUND_HALF_UP).to_i
    portions = active_periods.map do |period|
      numerator = total_cents * period.share_bps
      { period:, cents: numerator / 10_000, remainder: numerator % 10_000 }
    end
    remaining_cents = total_cents - portions.sum { |portion| portion[:cents] }
    portions.sort_by { |portion| [ -portion[:remainder], portion[:period].financial_entity.name.downcase,
      portion[:period].financial_entity_id ] }.first(remaining_cents).each { |portion| portion[:cents] += 1 }

    shares = portions.sort_by { |portion| [ portion[:period].financial_entity.name.downcase,
      portion[:period].financial_entity_id ] }.map do |portion|
      Share.new(entity: portion[:period].financial_entity, share_bps: portion[:period].share_bps,
        gross_amount_aud: BigDecimal(portion[:cents].to_s) / 100)
    end
    result(:ready, date:, shares:, total_share_bps:)
  end

  def self.result(status, date: nil, shares: [], total_share_bps: 0)
    Result.new(status:, date:, shares:, total_share_bps:)
  end
  private_class_method :result
end
