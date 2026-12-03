class Receipt::BankReconciliation
  class NotEligible < StandardError; end
  class ConflictingAllocation < StandardError; end

  MATCH_WINDOW_DAYS = 14
  AMOUNT_TOLERANCE = BigDecimal("0.01")

  attr_reader :receipt, :user

  def initialize(receipt:, user:)
    @receipt = receipt
    @user = user
  end

  def eligible?
    return false unless receipt.user_id == user.id || (user.admin? && receipt.user_id.nil?)

    source_transaction = receipt.matched_transaction
    source_entry = source_transaction&.entry
    return false unless source_transaction&.extra&.dig("created_from_receipt_id") == receipt.id
    return false unless source_entry&.account&.manual? && AccountPolicy.new(user, source_entry.account).permits?(:write)
    return false unless user.family_id == receipt.family_id && source_entry.amount.positive? && !source_entry.excluded?
    return false if source_entry.external_id.present? || source_entry.import_id.present? || source_entry.reconciled_by_statement_id.present?
    return false if source_entry.parent_entry_id.present? || source_entry.child_entries.exists? || source_entry.recurring_allocations.exists?
    return false if source_transaction.transfer_id.present? || source_transaction.attachments.attached?
    return false if source_transaction.receipts.where.not(id: receipt.id).exists?

    true
  end

  def candidates
    return [] unless eligible?

    source_entry = receipt.matched_transaction.entry
    user.family.entries.joins(:account).merge(Account.annotatable_by(user))
      .where(entryable_type: "Transaction", currency: source_entry.currency)
      .where(amount: (source_entry.amount - AMOUNT_TOLERANCE)..(source_entry.amount + AMOUNT_TOLERANCE))
      .where(date: (source_entry.date - MATCH_WINDOW_DAYS.days)..(source_entry.date + MATCH_WINDOW_DAYS.days))
      .where("entries.external_id IS NOT NULL OR entries.import_id IS NOT NULL")
      .includes(:account)
      .order(date: :desc)
      .select { |entry| target_eligible?(entry, source_entry: source_entry) }
  end

  def reconcile!(target_entry)
    source_entry = nil

    ApplicationRecord.transaction do
      receipt.lock!
      raise NotEligible unless eligible?

      source_transaction = receipt.matched_transaction
      source_entry = source_transaction.entry
      source_entry.lock!
      target_entry.lock!
      source_transaction.lock!
      target_transaction = target_entry.transaction
      target_transaction.lock! if target_transaction
      raise NotEligible unless eligible? && target_eligible?(target_entry, source_entry: source_entry)
      raise ConflictingAllocation unless allocations_compatible?(source_transaction, target_transaction)

      copied = {}
      copied[:financial_entity] = source_transaction.financial_entity if source_transaction.financial_entity && !target_transaction.financial_entity
      copied[:category] = source_transaction.category if source_transaction.category && !target_transaction.category
      copied[:tax_category_code] = source_transaction.tax_category_code if source_transaction.tax_category_code && !target_transaction.tax_category_code
      copied[:deductible_use_percentage] = source_transaction.deductible_use_percentage if source_transaction.deductible_use_percentage && !target_transaction.deductible_use_percentage
      copied[:merchant] = source_transaction.merchant if source_transaction.merchant && !target_transaction.merchant
      target_transaction.update!(copied) if copied.any?
      target_transaction.lock_attr!(:financial_entity_id) if copied.key?(:financial_entity)

      new_tags = source_transaction.tags.where.not(id: target_transaction.tags.select(:id)).to_a
      target_transaction.tags << new_tags if new_tags.any?

      notes = merged_notes(target_entry.notes, source_entry.notes)
      notes_changed = notes != target_entry.notes
      target_entry.update!(notes: notes) if notes_changed

      receipt.update!(matched_transaction: target_transaction)
      source_transaction.update!(extra: source_transaction.extra.merge(
        "receipt_reconciliation" => {
          "receipt_id" => receipt.id,
          "target_entry_id" => target_entry.id,
          "original_amount" => source_entry.amount.to_s("F"),
          "currency" => source_entry.currency,
          "reconciled_at" => Time.current.iso8601
        }
      ))
      source_entry.update!(amount: 0, excluded: true)
      target_entry.mark_user_modified! if copied.any? || new_tags.any? || notes_changed
    end

    source_entry.sync_account_later
    target_entry
  end

  private

    def target_eligible?(entry, source_entry:)
      return false unless entry.account&.family_id == receipt.family_id && AccountPolicy.new(user, entry.account).permits?(:annotate)
      return false unless entry.transaction? && entry.transaction && entry.id != source_entry.id
      return false unless entry.external_id.present? || entry.import_id.present?
      return false if entry.excluded? || entry.amount <= 0 || entry.transaction.pending? || entry.transaction.transfer_id.present?
      return false if entry.parent_entry_id.present? || entry.child_entries.exists?

      entry.currency == source_entry.currency &&
        (entry.amount - source_entry.amount).abs <= AMOUNT_TOLERANCE &&
        (entry.date - source_entry.date).abs <= MATCH_WINDOW_DAYS
    end

    def allocations_compatible?(source, target)
      %i[financial_entity_id category_id merchant_id tax_category_code deductible_use_percentage].all? do |attribute|
        source_value = source.public_send(attribute)
        target_value = target.public_send(attribute)
        source_value.nil? || target_value.nil? || source_value == target_value
      end
    end

    def merged_notes(target_notes, source_notes)
      return target_notes if source_notes.blank?
      return source_notes if target_notes.blank?
      return target_notes if target_notes.split(/\n{2,}/).map(&:strip).include?(source_notes.strip)

      "#{target_notes}\n\n#{source_notes}"
    end
end
