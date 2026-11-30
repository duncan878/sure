class Receipt::InboxReconciler
  def self.call(family)
    entries_by_user = {}
    matched = 0

    family.receipts.unmatched.where.not(purchased_on: nil).where.not(recorded_amount: nil)
      .includes(:user, file_attachment: :blob).find_each do |receipt|
      user = receipt.user
      next unless user && !user.guest?

      entries = entries_by_user[user.id] ||= family.entries.joins(:account).merge(Account.annotatable_by(user))
      matched += 1 if Receipt::AutoMatcher.call(receipt, entries:, user:)
    end

    matched
  end
end
