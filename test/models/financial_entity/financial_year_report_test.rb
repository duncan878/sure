require "test_helper"

class FinancialEntity::FinancialYearReportTest < ActiveSupport::TestCase
  setup do
    @user = users(:family_admin)
    @family = @user.family
    @account = accounts(:depository)
    @transaction = transactions(:one)
    @entity = @family.financial_entities.create!(name: "Business", kind: "business")
    @other_entity = @family.financial_entities.create!(name: "Personal", kind: "personal")
    transactions(:transfer_out).update!(financial_entity: @other_entity)
    @year = Date.current.month >= 7 ? Date.current.year : Date.current.year - 1
  end

  test "uses the account default until a transaction has its own entity" do
    @account.update!(financial_entity: @entity)

    assert_equal 1, report(@entity).transaction_count
    assert_equal 10, report(@entity).expense_money.amount
    assert_equal 12, report(@entity).monthly_cashflow.size
    assert_equal Date.new(@year, 7, 1), report(@entity).monthly_cashflow.first.month
    assert_equal Date.new(@year + 1, 6, 1), report(@entity).monthly_cashflow.last.month
    assert_equal report(@entity).expense_money,
      report(@entity).monthly_cashflow.sum(Money.new(0, @family.currency), &:expenses)
    month = @transaction.entry.date.beginning_of_month
    assert_equal 10, report(@entity).monthly_cashflow.find { |row| row.month == month }.expenses.amount
    assert_equal [ "Food & Drink" ], report(@entity).expense_categories.map(&:name)
    assert_equal 10, report(@entity).expense_categories.first.amount.amount
    personal_before = report(@other_entity).expense_money.amount

    @transaction.update!(financial_entity: @other_entity)

    assert_equal 0, report(@entity).transaction_count
    assert_empty report(@entity).expense_categories
    assert_equal 2, report(@other_entity).transaction_count
    assert_equal personal_before + 10, report(@other_entity).expense_money.amount
  end

  test "uses July through June rather than the calendar year" do
    @account.update!(financial_entity: @entity)
    @transaction.entry.update!(date: Date.new(@year, 6, 30))

    assert_equal 0, report(@entity).transaction_count
    assert_equal 1, report(@entity, @year - 1).transaction_count
  end

  test "rejects a user from another family" do
    assert_raises(ArgumentError) do
      FinancialEntity::FinancialYearReport.new(entity: @entity, user: users(:empty), start_year: @year)
    end
  end

  test "counts only visible unmatched receipts for this entity and financial year" do
    create_receipt = ->(user:, entity:, date:, transaction: nil) do
      receipt = @family.receipts.new(
        user:, financial_entity: entity, purchased_on: date,
        matched_transaction: transaction, name: "Receipt evidence"
      )
      receipt.file.attach(io: StringIO.new("receipt bytes"), filename: "receipt.png", content_type: "image/png")
      receipt.save!
    end
    year_date = Date.new(@year, 8, 2)
    create_receipt.call(user: @user, entity: @entity, date: year_date)
    create_receipt.call(user: nil, entity: @entity, date: year_date)
    create_receipt.call(user: users(:family_member), entity: @entity, date: year_date)
    create_receipt.call(user: @user, entity: @other_entity, date: year_date)
    create_receipt.call(user: @user, entity: @entity, date: Date.new(@year - 1, 6, 30))
    create_receipt.call(user: @user, entity: @entity, date: year_date, transaction: @transaction)

    assert_equal 2, report(@entity).unmatched_receipt_count
    assert_equal 1, FinancialEntity::FinancialYearReport.new(
      entity: @entity, user: users(:family_member), start_year: @year
    ).unmatched_receipt_count
    assert_equal 0, report(@other_entity, @year - 1).unmatched_receipt_count
  end

  private

    def report(entity, year = @year)
      FinancialEntity::FinancialYearReport.new(entity: entity, user: @user, start_year: year)
    end
end
