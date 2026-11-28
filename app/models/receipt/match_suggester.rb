class Receipt::MatchSuggester
  def self.call(receipt, entries)
    return [] if receipt.transaction_id || receipt.suggested_amount.nil?

    date = receipt.purchased_on || receipt.suggested_purchased_on
    return [] unless date
    amount = receipt.suggested_amount
    entries.where(entryable_type: "Transaction", date: (date - 7.days)..(date + 7.days))
      .where(amount: (amount - 0.01)..(amount + 0.01))
      .where(currency: [ nil, "AUD" ])
      .includes(:account)
      .limit(20)
      .sort_by { |entry| [ (entry.date - date).abs, entry.name.to_s ] }
      .first(5)
  end
end
