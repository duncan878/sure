class FinancialEntity::TagBackfill
  BATCH_SIZE = 500
  Result = Data.define(:transactions, :receipts, :more_remaining)

  def self.entity_tags(family)
    family.tags.where("name ILIKE ?", "Entity:%")
  end

  def initialize(user:, tag:, entity:, annotatable_entries:)
    raise ArgumentError, "Tag and entity must belong to the user's family" unless
      tag.family_id == user.family_id && entity.family_id == user.family_id

    @user = user
    @tag = tag
    @entity = entity
    @annotatable_entries = annotatable_entries
  end

  def call
    transactions = 0
    receipts = 0

    eligible_transactions.limit(BATCH_SIZE).each do |transaction|
      transaction.with_lock do
        next if transaction.financial_entity_id || transaction.transfer?

        transaction.update!(financial_entity: @entity)
        transaction.lock_attr!(:financial_entity_id)
        transactions += 1
      end
    end

    eligible_receipts.limit(BATCH_SIZE).each do |receipt|
      receipt.with_lock do
        next if receipt.transaction_id || receipt.financial_entity_id

        receipt.update!(financial_entity: @entity)
        receipts += 1
      end
    end

    Result.new(transactions:, receipts:,
      more_remaining: eligible_transactions.exists? || eligible_receipts.exists?)
  end

  private

    def eligible_transactions
      @user.family.transactions
        .where(id: Tagging.where(tag: @tag, taggable_type: "Transaction").select(:taggable_id))
        .where(id: @annotatable_entries.where(entryable_type: "Transaction").select(:entryable_id))
        .where(financial_entity_id: nil)
        .where.not(kind: Transaction::TRANSFER_KINDS)
        .where.not(id: conflicting_ids("Transaction"))
        .includes(entry: :account)
    end

    def eligible_receipts
      @user.family.receipts.visible_to(@user).unmatched.tagged_with(@tag.id)
        .where(financial_entity_id: nil)
        .where.not(id: conflicting_ids("Receipt"))
    end

    def conflicting_ids(type)
      Tagging.where(taggable_type: type, tag_id: self.class.entity_tags(@user.family).select(:id))
        .group(:taggable_id).having("COUNT(DISTINCT taggings.tag_id) > 1").select(:taggable_id)
    end
end
