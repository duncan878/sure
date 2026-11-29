class Receipt::AutoMatcher
  MAX_POSTING_DELAY = 3.days

  def self.call(receipt, entries:, user:)
    return false if receipt.transaction_id || receipt.purchased_on.blank? || receipt.recorded_amount.blank?
    return false if receipt.name == receipt.file.filename.to_s

    name = normalized_name(receipt.name)
    return false if name.length < 5

    candidates = entries.joins(:account)
      .merge(Entry.excluding_scheduled)
      .where(entryable_type: "Transaction", date: receipt.purchased_on..(receipt.purchased_on + MAX_POSTING_DELAY))
      .where(excluded: false)
      .where(amount: receipt.recorded_amount)
      .where("COALESCE(entries.currency, accounts.currency) = ?", receipt.amount_currency)
      .select { |entry| normalized_name(entry.name) == name }
    return false unless candidates.one?

    transaction = candidates.first.transaction
    return false if transaction.pending? || transaction.transfer? || transaction.extra&.key?("created_from_receipt_id")

    receipt.match_to_transaction!(transaction, user:, only_if_unclaimed: true)
  rescue Receipt::ActivityEntityNotAuthorized, Receipt::EntityConflict
    false
  end

  def self.normalized_name(name)
    name.to_s.downcase.gsub(/[^[:alnum:]]+/, " ").squish
  end
  private_class_method :normalized_name
end
