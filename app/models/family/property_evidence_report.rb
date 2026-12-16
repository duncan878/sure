class Family::PropertyEvidenceReport
  Record = Data.define(:receipt, :split, :status) do
    def ready? = status == :ready
    def matched? = receipt.transaction_id.present?
  end
  TransactionRecord = Data.define(:transaction, :split, :status) do
    def ready? = status.in?([ :ready, :missing_evidence ])
  end
  OwnerRow = Data.define(:owner, :code, :matched_aud, :unmatched_aud, :recorded_use_aud,
    :unrecorded_use_count, :receipt_count, :transaction_aud, :transaction_count)

  attr_reader :family, :user, :start_year, :entity, :code, :tag

  def initialize(family:, user:, start_year:, entity: nil, code: nil, tag: nil)
    raise ArgumentError, "User, financial entity and tag must belong to the family" if
      user.family_id != family.id || (entity && entity.family_id != family.id) || (tag && tag.family_id != family.id)

    @family = family
    @user = user
    @start_year = start_year
    @entity = entity
    @code = code
    @tag = tag
  end

  def records
    @records ||= begin
      receipts = receipt_scope.includes(:property_account, :financial_entity,
        { matched_transaction: { entry: :account } }, file_attachment: :blob)
        .order(created_at: :desc, id: :desc).to_a
      periods = family.property_ownership_periods.where(property_account_id: receipts.map(&:property_account_id).uniq)
        .includes(:financial_entity).group_by(&:property_account_id)
      matched_ids = receipts.filter_map(&:transaction_id).uniq
      match_counts = family.receipts.where(transaction_id: matched_ids).group(:transaction_id).count
      duplicate_counts = Receipt::PotentialDuplicates.counts_for(
        receipts:, visible_scope: family.receipts.visible_to(user))
      finance_account_ids = user.finance_accounts.pluck(:id).to_set

      receipts.map do |receipt|
        split = Receipt::PropertyOwnershipSplit.call(receipt, periods: periods.fetch(receipt.property_account_id, []))
        status = if !split.ready?
          split.status
        elsif duplicate_counts.fetch(receipt.id, 0).positive?
          :duplicate_file
        elsif receipt.transaction_id && match_counts.fetch(receipt.transaction_id, 0) > 1
          :multiple_matched_receipts
        elsif receipt.transaction_id && !matched_expense_agrees?(receipt, finance_account_ids)
          :matched_amount_unconfirmed
        else
          :ready
        end
        Record.new(receipt:, split:, status:)
      end
    end
  end

  def owner_rows
    @owner_rows ||= begin
      totals = {}
      visible_records.select(&:ready?).each do |record|
        record.split.shares.each do |share|
          next if entity && share.entity.id != entity.id

          category_code = record.receipt.activity_tax_category_code
          key = [ share.entity.id, category_code ]
          totals[key] ||= { owner: share.entity, code: category_code,
                            matched_aud: BigDecimal("0"), unmatched_aud: BigDecimal("0"),
                            transaction_aud: BigDecimal("0"), transaction_count: 0,
                            recorded_use_aud: BigDecimal("0"), unrecorded_use_count: 0, receipt_count: 0 }
          total = totals[key]
          field = record.matched? ? :matched_aud : :unmatched_aud
          total[field] += share.gross_amount_aud
          if share.recorded_use_amount_aud
            total[:recorded_use_aud] += share.recorded_use_amount_aud
          else
            total[:unrecorded_use_count] += 1
          end
          total[:receipt_count] += 1
        end
      end
      visible_transaction_records.select(&:ready?).each do |record|
        record.split.shares.each do |share|
          next if entity && share.entity.id != entity.id

          key = [ share.entity.id, record.transaction.tax_category_code ]
          totals[key] ||= { owner: share.entity, code: record.transaction.tax_category_code,
                            matched_aud: BigDecimal("0"), unmatched_aud: BigDecimal("0"),
                            transaction_aud: BigDecimal("0"), transaction_count: 0,
                            recorded_use_aud: BigDecimal("0"), unrecorded_use_count: 0, receipt_count: 0 }
          total = totals[key]
          total[:transaction_aud] += share.gross_amount_aud
          total[:transaction_count] += 1
          if share.recorded_use_amount_aud
            total[:recorded_use_aud] += share.recorded_use_amount_aud
          else
            total[:unrecorded_use_count] += 1
          end
        end
      end
      totals.values.map { |values| OwnerRow.new(**values) }
        .sort_by { |row| [ row.owner.name.downcase, row.code ? TaxCategory.label(row.code).to_s : "" ] }
    end
  end

  def visible_records
    @visible_records ||= records.select do |record|
      (entity.nil? || owner_property_ids.include?(record.receipt.property_account_id)) &&
        (code.nil? || record.receipt.activity_tax_category_code == (code == "unclassified" ? nil : code))
    end
  end

  def transaction_records
    @transaction_records ||= begin
      transactions = transaction_scope.includes(:tags, :property_account, entry: :account)
        .with_attached_attachments.order("entries.date DESC, entries.id DESC").to_a
      periods = family.property_ownership_periods.where(property_account_id: transactions.map(&:property_account_id).uniq)
        .includes(:financial_entity).group_by(&:property_account_id)
      transactions.map do |transaction|
        split = Receipt::PropertyOwnershipSplit.for_transaction(transaction,
          periods: periods.fetch(transaction.property_account_id, []))
        status = if transaction.transfer? || transaction.entry.excluded?
          :not_property_activity
        elsif !split.ready?
          split.status
        elsif transaction.attachments.empty?
          :missing_evidence
        else
          :ready
        end
        TransactionRecord.new(transaction:, split:, status:)
      end
    end
  end

  def visible_transaction_records = transaction_records

  def review_count
    visible_records.count { |record| !record.ready? } +
      visible_transaction_records.count { |record| record.status != :ready }
  end

  private

    def receipt_scope
      scope = family.receipts.visible_to(user)
        .where(property_account_id: user.accessible_accounts.where(accountable_type: "Property").select(:id))
        .for_financial_year(start_year, time_zone: family.resolved_time_zone)
      scope = scope.where(property_account_id: owner_property_ids.to_a) if entity
      if tag
        tagged_receipts = Tagging.where(tag_id: tag.id, taggable_type: "Receipt").select(:taggable_id)
        tagged_transactions = Tagging.where(tag_id: tag.id, taggable_type: "Transaction").select(:taggable_id)
        scope = scope.where(id: tagged_receipts).or(scope.where(transaction_id: tagged_transactions))
      end
      scope
    end

    def transaction_scope
      accessible_properties = user.accessible_accounts.where(accountable_type: "Property")
      scope = family.transactions.visible.excluding_pending.merge(Entry.excluding_scheduled)
        .where(accounts: { id: user.finance_accounts.select(:id) })
        .where(entries: { date: Date.new(start_year, 7, 1)..Date.new(start_year + 1, 6, 30) })
        .where(property_account_id: accessible_properties.select(:id))
      scope = scope.where(property_account_id: owner_property_ids.to_a) if entity
      scope = scope.where(tax_category_code: code == "unclassified" ? nil : code) if code
      scope = scope.where(id: Tagging.where(tag_id: tag.id, taggable_type: "Transaction").select(:taggable_id)) if tag
      property_receipts = family.receipts.visible_to(user).where.not(property_account_id: nil)
      scope.where.not(id: property_receipts.where.not(transaction_id: nil).select(:transaction_id))
    end

    def owner_property_ids
      @owner_property_ids ||= family.property_ownership_periods.where(financial_entity_id: entity.id)
        .distinct.pluck(:property_account_id).to_set
    end

    def matched_expense_agrees?(receipt, finance_account_ids)
      entry = receipt.matched_transaction&.entry
      entry && finance_account_ids.include?(entry.account_id) && entry.amount.positive? &&
        entry.currency == "AUD" && entry.amount.round(2) == receipt.recorded_amount.round(2)
    end
end
