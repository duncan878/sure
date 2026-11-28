class FinancialEntity::FinancialYearReport
  attr_reader :entity, :user, :start_year

  def initialize(entity:, user:, start_year:)
    raise ArgumentError, "User and financial entity must belong to the same family" unless user.family_id == entity.family_id

    @entity = entity
    @user = user
    @start_year = start_year
  end

  def start_date = Date.new(start_year, 7, 1)
  def end_date = Date.new(start_year + 1, 6, 30)

  def income_money = Money.new(rows.select { |row| row.classification == "income" }.sum(&:total), entity.family.currency)
  def expense_money = Money.new(rows.select { |row| row.classification == "expense" }.sum(&:total), entity.family.currency)
  def net_money = income_money - expense_money
  def transaction_count = rows.sum(&:transactions_count)

  private

    def rows
      @rows ||= IncomeStatement::Totals.new(
        entity.family,
        transactions_scope: transactions,
        date_range: start_date..end_date,
        include_trades: false,
        included_account_ids: user.finance_accounts.pluck(:id)
      ).call
    end

    def transactions
      period = Period.custom(start_date: start_date, end_date: end_date)
      entity.family.transactions.visible.excluding_pending.merge(Entry.excluding_scheduled)
        .in_period(period)
        .where("COALESCE(transactions.financial_entity_id, accounts.financial_entity_id) = ?", entity.id)
    end
end
