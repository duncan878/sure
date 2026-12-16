class Receipt::PropertyOwnershipSplit
  TransactionInput = Data.define(:family_id, :property_account_id, :purchased_on,
    :recorded_amount, :amount_currency, :activity_deductible_use_percentage)

  def self.for_transaction(transaction, periods:)
    entry = transaction.entry
    input = TransactionInput.new(family_id: entry.account.family_id,
      property_account_id: transaction.property_account_id, purchased_on: entry.date,
      recorded_amount: entry.amount.abs, amount_currency: entry.currency,
      activity_deductible_use_percentage: transaction.deductible_use_percentage)
    call(input, periods:)
  end

  Share = Data.define(:entity, :period, :share_bps, :gross_amount_aud, :recorded_use_amount_aud) do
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
      .map do |period|
        Share.new(entity: period.financial_entity, period:, share_bps: period.share_bps,
          gross_amount_aud: nil, recorded_use_amount_aud: nil)
      end
    return result(:incomplete_shares, date:, shares:, total_share_bps:) if total_share_bps < 10_000
    return result(:invalid_shares, date:, shares:, total_share_bps:) if total_share_bps > 10_000

    return result(:missing_amount, date:, shares:, total_share_bps:) unless receipt.recorded_amount
    return result(:non_aud_amount, date:, shares:, total_share_bps:) unless receipt.amount_currency == "AUD"

    total_cents = (receipt.recorded_amount * 100).round(0, BigDecimal::ROUND_HALF_UP).to_i
    gross_cents = allocate_cents(total_cents, active_periods)
    use_percentage = receipt.activity_deductible_use_percentage
    recorded_use_cents = if use_percentage
      use_total_cents = (BigDecimal(total_cents.to_s) * use_percentage / 100)
        .round(0, BigDecimal::ROUND_HALF_UP).to_i
      allocate_cents(use_total_cents, active_periods)
    end

    shares = active_periods.sort_by { |period| [ period.financial_entity.name.downcase, period.financial_entity_id ] }
      .map do |period|
        Share.new(entity: period.financial_entity, period:, share_bps: period.share_bps,
          gross_amount_aud: BigDecimal(gross_cents.fetch(period).to_s) / 100,
          recorded_use_amount_aud: recorded_use_cents && BigDecimal(recorded_use_cents.fetch(period).to_s) / 100)
      end
    result(:ready, date:, shares:, total_share_bps:)
  end

  def self.allocate_cents(total_cents, periods)
    portions = periods.map do |period|
      numerator = total_cents * period.share_bps
      { period:, cents: numerator / 10_000, remainder: numerator % 10_000 }
    end
    remaining_cents = total_cents - portions.sum { |portion| portion[:cents] }
    portions.sort_by { |portion| [ -portion[:remainder], portion[:period].financial_entity.name.downcase,
      portion[:period].financial_entity_id ] }.first(remaining_cents).each { |portion| portion[:cents] += 1 }
    portions.to_h { |portion| [ portion[:period], portion[:cents] ] }
  end
  private_class_method :allocate_cents

  def self.result(status, date: nil, shares: [], total_share_bps: 0)
    Result.new(status:, date:, shares:, total_share_bps:)
  end
  private_class_method :result
end
