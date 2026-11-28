class Receipt::MatchSuggester
  def self.call(receipt, entries)
    return [] if receipt.transaction_id

    date = receipt.purchased_on || receipt.suggested_purchased_on
    amount = receipt.recorded_amount || receipt.suggested_amount
    return [] unless date && amount
    currency = receipt.recorded_amount ? receipt.amount_currency : "AUD"
    entries.where(entryable_type: "Transaction", date: (date - 7.days)..(date + 7.days))
      .where(amount: (amount - 0.01)..(amount + 0.01))
      .where("COALESCE(entries.currency, accounts.currency) = ?", currency)
      .includes(:account)
      .limit(20)
      .sort_by { |entry| [ (entry.date - date).abs, entry.name.to_s ] }
      .first(5)
  end
end
