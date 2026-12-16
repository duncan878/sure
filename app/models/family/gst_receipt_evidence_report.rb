class Family::GstReceiptEvidenceReport
  Row = Data.define(:quarter, :receipt_count, :gst_shown_aud, :gst_unrecorded_count)

  QUARTERS = {
    "1" => 7,
    "2" => 10,
    "3" => 1,
    "4" => 4
  }.freeze
  REFERENCE_DATE_SQL = "CASE WHEN receipts.transaction_id IS NOT NULL THEN gst_entries.date ELSE receipts.purchased_on END".freeze
  QUARTER_SQL = <<~SQL.squish.freeze
    CASE
      WHEN #{REFERENCE_DATE_SQL} IS NULL THEN 0
      WHEN EXTRACT(MONTH FROM #{REFERENCE_DATE_SQL}) BETWEEN 7 AND 9 THEN 1
      WHEN EXTRACT(MONTH FROM #{REFERENCE_DATE_SQL}) BETWEEN 10 AND 12 THEN 2
      WHEN EXTRACT(MONTH FROM #{REFERENCE_DATE_SQL}) BETWEEN 1 AND 3 THEN 3
      ELSE 4
    END
  SQL

  attr_reader :family, :user, :start_year, :entity

  def initialize(family:, user:, start_year:, entity: nil)
    raise ArgumentError, "User and financial entity must belong to the family" if
      user.family_id != family.id || (entity && entity.family_id != family.id)

    @family = family
    @user = user
    @start_year = start_year
    @entity = entity
  end

  def receipts
    @receipts ||= begin
      scope = family.receipts.visible_to(user)
        .joins("LEFT JOIN transactions gst_transactions ON gst_transactions.id = receipts.transaction_id")
        .joins("LEFT JOIN entries gst_entries ON gst_entries.entryable_type = 'Transaction' AND gst_entries.entryable_id = gst_transactions.id")
      start_on = Date.new(start_year, 7, 1)
      end_on = Date.new(start_year + 1, 7, 1)
      matched = scope.where("receipts.transaction_id IS NOT NULL AND gst_entries.date >= ? AND gst_entries.date < ?", start_on, end_on)
      unmatched = scope.where(transaction_id: nil).for_financial_year(start_year, time_zone: family.resolved_time_zone)
      scope = matched.or(unmatched)
      scope = scope.for_activity_financial_entity(entity.id) if entity
      scope
    end
  end

  def rows
    @rows ||= begin
      values = receipts.group(Arel.sql(QUARTER_SQL)).pluck(
        Arel.sql(QUARTER_SQL), Arel.sql("COUNT(*)"),
        Arel.sql("COALESCE(SUM(receipts.gst_shown_amount_aud), 0)"),
        Arel.sql("COUNT(*) FILTER (WHERE receipts.gst_shown_amount_aud IS NULL)")
      ).index_by(&:first)

      (1..4).map { |quarter| row(quarter, values) } + [ row(0, values) ]
    end
  end

  def filtered_receipts(quarter = nil)
    scope = receipts
    if quarter == "unconfirmed"
      scope = scope.where("#{REFERENCE_DATE_SQL} IS NULL")
    elsif quarter.present?
      start_on, end_on = quarter_dates(quarter)
      scope = scope.where("#{REFERENCE_DATE_SQL} >= ? AND #{REFERENCE_DATE_SQL} < ?", start_on, end_on)
    end
    scope.includes(:financial_entity, matched_transaction: [ :financial_entity, { entry: { account: :financial_entity } } ])
      .order(Arel.sql("#{REFERENCE_DATE_SQL} DESC NULLS LAST, receipts.created_at DESC, receipts.id DESC"))
  end

  def quarter_dates(quarter)
    start_month = QUARTERS.fetch(quarter)
    start_on = Date.new(start_month >= 7 ? start_year : start_year + 1, start_month, 1)
    [ start_on, start_on >> 3 ]
  end

  private

    def row(quarter, values)
      value = values[quarter] || [ quarter, 0, 0, 0 ]
      Row.new(quarter: quarter.zero? ? "unconfirmed" : quarter.to_s,
        receipt_count: value[1], gst_shown_aud: value[2], gst_unrecorded_count: value[3])
    end
end
