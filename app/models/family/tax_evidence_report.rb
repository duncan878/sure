class Family::TaxEvidenceReport
  Row = Data.define(:code, :transaction_count, :transaction_aud, :transaction_unconverted_count,
                    :receipt_count, :receipt_aud, :receipt_uncounted_count, :document_count)

  attr_reader :family, :user, :start_year, :entity, :tag

  def initialize(family:, user:, start_year:, entity: nil, tag: nil)
    raise ArgumentError, "User, financial entity and tag must belong to the family" if
      user.family_id != family.id || (entity && entity.family_id != family.id) || (tag && tag.family_id != family.id)

    @family = family
    @user = user
    @start_year = start_year
    @entity = entity
    @tag = tag
  end

  def start_date = Date.new(start_year, 7, 1)
  def end_date = Date.new(start_year + 1, 6, 30)

  def linked_sole_trader_reports
    @linked_sole_trader_reports ||= if entity&.kind == "personal"
      entity.sole_trader_businesses.order(:name).map do |business|
        FinancialEntity::FinancialYearReport.new(entity: business, user:, start_year:)
      end
    else
      []
    end
  end

  def transactions
    @transactions ||= begin
      scope = family.transactions.visible.excluding_pending.merge(Entry.excluding_scheduled)
        .where(accounts: { id: user.finance_accounts.select(:id) })
        .where(entries: { date: start_date..end_date })
        .where("transactions.tax_category_code IS NOT NULL OR (entries.excluded = FALSE AND transactions.transfer_id IS NULL)")
      scope = scope.where("COALESCE(transactions.financial_entity_id, accounts.financial_entity_id) = ?", entity.id) if entity
      if tag
        tagged_transactions = Tagging.where(tag_id: tag.id, taggable_type: "Transaction").select(:taggable_id)
        tagged_receipts = family.receipts.visible_to(user).tagged_with(tag.id).where.not(transaction_id: nil).select(:transaction_id)
        scope = scope.where(id: tagged_transactions).or(scope.where(id: tagged_receipts))
      end
      scope
    end
  end

  def unmatched_receipts
    @unmatched_receipts ||= begin
      scope = family.receipts.visible_to(user).unmatched
        .for_financial_year(start_year, time_zone: family.resolved_time_zone)
      scope = scope.for_activity_financial_entity(entity.id) if entity
      scope = scope.tagged_with(tag.id) if tag
      scope
    end
  end

  def documents
    @documents ||= begin
      scope = family.tax_documents.visible_to(user).where(financial_year: start_year)
      scope = scope.where(financial_entity_id: entity.id) if entity
      scope = scope.tagged_with(tag.id) if tag
      scope
    end
  end

  def rows
    @rows ||= begin
      transaction_values = transactions.group("transactions.tax_category_code").pluck(
        Arel.sql("transactions.tax_category_code"),
        Arel.sql("COUNT(*)"),
        Arel.sql("COALESCE(SUM(CASE WHEN entries.currency = 'AUD' THEN ABS(entries.amount) ELSE 0 END), 0)"),
        Arel.sql("COUNT(*) FILTER (WHERE entries.currency IS DISTINCT FROM 'AUD')")
      ).index_by(&:first)
      receipt_values = unmatched_receipts.group("receipts.tax_category_code").pluck(
        Arel.sql("receipts.tax_category_code"),
        Arel.sql("COUNT(*)"),
        Arel.sql("COALESCE(SUM(CASE WHEN receipts.amount_currency = 'AUD' THEN receipts.recorded_amount ELSE 0 END), 0)"),
        Arel.sql("COUNT(*) FILTER (WHERE receipts.amount_currency IS DISTINCT FROM 'AUD' OR receipts.recorded_amount IS NULL)")
      ).index_by(&:first)
      document_counts = documents.group(:tax_category_code).count

      (transaction_values.keys | receipt_values.keys | document_counts.keys)
        .sort_by { |code| [ code.nil? ? 0 : 1, TaxCategory.label(code).to_s ] }.map do |code|
        transaction = transaction_values[code] || [ code, 0, 0, 0 ]
        receipt = receipt_values[code] || [ code, 0, 0, 0 ]
        Row.new(code:, transaction_count: transaction[1], transaction_aud: transaction[2],
                transaction_unconverted_count: transaction[3], receipt_count: receipt[1],
                receipt_aud: receipt[2], receipt_uncounted_count: receipt[3],
                document_count: document_counts.fetch(code, 0))
      end
    end
  end

  def filtered_transactions(code)
    filter_code(transactions, code).includes(:financial_entity, entry: { account: :financial_entity })
      .order("entries.date DESC, entries.id DESC")
  end

  def filtered_unmatched_receipts(code, needs_details: false)
    scope = filter_code(unmatched_receipts, code)
    scope = scope.missing_tax_evidence_details if needs_details
    scope.includes(:financial_entity, file_attachment: :blob)
      .order(created_at: :desc, id: :desc)
  end

  private

    def filter_code(scope, code)
      return scope if code.nil?

      scope.where(tax_category_code: code == "unclassified" ? nil : code)
    end
end
