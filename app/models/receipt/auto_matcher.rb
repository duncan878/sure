class Receipt::AutoMatcher
  MAX_POSTING_DELAY = 3.days

  def self.call(receipt, entries:, user:)
    return false if receipt.transaction_id || receipt.purchased_on.blank? || receipt.recorded_amount.blank?
    return false if receipt.name == receipt.file.filename.to_s

    name = normalized_name(receipt.name)
    return false if name.length < 5
    return false if duplicate_unmatched_receipt?(receipt, name)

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
  rescue Receipt::ActivityAllocationNotAuthorized, Receipt::EntityConflict, Receipt::CategoryConflict,
    Receipt::TaxCategoryConflict, Receipt::DeductibleUseConflict, Receipt::PropertyConflict
    false
  end

  def self.normalized_name(name)
    name.to_s.downcase.gsub(/[^[:alnum:]]+/, " ").squish
  end

  def self.duplicate_unmatched_receipt?(receipt, name)
    receipt.family.receipts.unmatched
      .where(recorded_amount: receipt.recorded_amount, amount_currency: receipt.amount_currency)
      .where(purchased_on: (receipt.purchased_on - MAX_POSTING_DELAY)..(receipt.purchased_on + MAX_POSTING_DELAY))
      .where.not(id: receipt.id)
      .pluck(:name)
      .any? { |other_name| normalized_name(other_name) == name }
  end
  private_class_method :normalized_name, :duplicate_unmatched_receipt?
end
