class FinancialEntity::FinancialYearReport
  CategoryRow = Data.define(:category_id, :name, :amount, :transactions_count)
  MonthRow = Data.define(:month, :income, :expenses, :net, :transactions_count)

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

  def unmatched_receipt_count
    return 0 if user.guest?

    @unmatched_receipt_count ||= Receipt.visible_to(user).unmatched
      .for_activity_financial_entity(entity.id).for_financial_year(start_year, time_zone: entity.family.resolved_time_zone).count
  end

  def expense_categories = category_rows("expense")
  def income_categories = category_rows("income")

  def monthly_cashflow
    @monthly_cashflow ||= (0...12).map do |index|
      month = start_date.next_month(index)
      month_rows = rows.select { |row| row.month == month }
      income = money(month_rows.select { |row| row.classification == "income" }.sum(&:total))
      expenses = money(month_rows.select { |row| row.classification == "expense" }.sum(&:total))
      MonthRow.new(month:, income:, expenses:, net: income - expenses,
                   transactions_count: month_rows.sum(&:transactions_count))
    end
  end

  private

    def category_rows(classification)
      grouped = rows.select { |row| row.classification == classification }.group_by(&:category_id)
      grouped.map do |category_id, category_rows|
        CategoryRow.new(
          category_id:,
          name: categories_by_id[category_id]&.name || I18n.t("sure_family.entities.uncategorized"),
          amount: money(category_rows.sum(&:total)),
          transactions_count: category_rows.sum(&:transactions_count)
        )
      end.sort_by { |row| [ -row.amount.amount, row.name ] }
    end

    def categories_by_id
      @categories_by_id ||= entity.family.categories.where(id: rows.filter_map(&:category_id).uniq).index_by(&:id)
    end

    def money(amount)
      Money.new(amount, entity.family.currency)
    end

    def rows
      @rows ||= IncomeStatement::Totals.new(
        entity.family,
        transactions_scope: transactions,
        date_range: start_date..end_date,
        include_trades: true,
        included_account_ids: user.finance_accounts.pluck(:id),
        group_by_month: true
      ).call
    end

    def transactions
      period = Period.custom(start_date: start_date, end_date: end_date)
      entity.family.transactions.visible.excluding_pending.merge(Entry.excluding_scheduled)
        .in_period(period)
        .where("COALESCE(transactions.financial_entity_id, accounts.financial_entity_id) = ?", entity.id)
    end
end
