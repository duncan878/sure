require "test_helper"

class Family::PropertyEvidenceReportTest < ActiveSupport::TestCase
  setup do
    @user = users(:family_admin)
    @family = @user.family
    @property = accounts(:property)
    @alex = @family.financial_entities.create!(name: "Alex", kind: "personal")
    @sam = @family.financial_entities.create!(name: "Sam", kind: "personal")
    @family.property_ownership_periods.create!(property_account: @property, financial_entity: @alex,
      share_bps: 6000, start_on: Date.new(2026, 7, 1))
    @family.property_ownership_periods.create!(property_account: @property, financial_entity: @sam,
      share_bps: 4000, start_on: Date.new(2026, 7, 1))
  end

  test "shows separate matched and unmatched gross shares for each legal owner" do
    unmatched = create_receipt(name: "Unmatched supplies", amount: BigDecimal("10.01"))
    unmatched.update!(deductible_use_percentage: BigDecimal("50"))
    transaction = transactions(:one)
    transaction.entry.update!(amount: 20, currency: "AUD", date: Date.new(2026, 8, 11))
    transaction.update!(tax_category_code: "rental_repairs", deductible_use_percentage: BigDecimal("75"))
    create_receipt(name: "Matched supplies", amount: 20, transaction:)

    report = build_report
    alex = report.owner_rows.find { |row| row.owner == @alex }
    sam = report.owner_rows.find { |row| row.owner == @sam }

    assert_equal BigDecimal("6.01"), alex.unmatched_aud
    assert_equal BigDecimal("12.00"), alex.matched_aud
    assert_equal BigDecimal("4.00"), sam.unmatched_aud
    assert_equal BigDecimal("8.00"), sam.matched_aud
    assert_equal BigDecimal("12.01"), alex.recorded_use_aud
    assert_equal BigDecimal("8.00"), sam.recorded_use_aud
    assert_equal 0, alex.unrecorded_use_count
    assert_equal 2, alex.receipt_count
    assert_equal 0, report.review_count

    alex_only = build_report(entity: @alex)
    assert_equal [ @alex ], alex_only.owner_rows.map(&:owner)
    assert_equal 2, alex_only.visible_records.size
  end

  test "splits a property transaction without a receipt and flags missing supporting evidence" do
    transaction = transactions(:one)
    transaction.entry.update!(date: Date.new(2026, 8, 11), amount: BigDecimal("10.01"), currency: "AUD")
    transaction.update!(property_account: @property, tax_category_code: "rental_repairs",
      deductible_use_percentage: 50)

    report = build_report
    assert_equal [ transaction ], report.visible_transaction_records.map(&:transaction)
    assert_equal :missing_evidence, report.visible_transaction_records.sole.status
    assert_equal 1, report.review_count
    alex = report.owner_rows.find { |row| row.owner == @alex }
    sam = report.owner_rows.find { |row| row.owner == @sam }
    assert_equal BigDecimal("6.01"), alex.transaction_aud
    assert_equal BigDecimal("4.00"), sam.transaction_aud
    assert_equal BigDecimal("3.01"), alex.recorded_use_aud
    assert_equal BigDecimal("2.00"), sam.recorded_use_aud
    assert_equal 1, alex.transaction_count
    assert_equal 0, alex.receipt_count

    create_receipt(name: "House supplies", amount: BigDecimal("10.01"), transaction:)
    with_receipt = build_report
    assert_empty with_receipt.visible_transaction_records
    assert_equal BigDecimal("6.01"), with_receipt.owner_rows.find { |row| row.owner == @alex }.matched_aud
  end

  test "does not put an excluded transaction in owner reference totals" do
    transaction = transactions(:one)
    transaction.entry.update!(date: Date.new(2026, 8, 11), amount: 25, currency: "AUD", excluded: true)
    transaction.update!(property_account: @property)

    report = build_report
    assert_equal :not_property_activity, report.visible_transaction_records.sole.status
    assert_empty report.owner_rows
    assert_equal 1, report.review_count
  end

  test "keeps an unrecorded use percentage distinct from zero percent" do
    create_receipt(name: "Use pending", amount: 10)
    zero_use = create_receipt(name: "Private use", amount: 10)
    zero_use.update!(deductible_use_percentage: 0)

    alex = build_report.owner_rows.find { |row| row.owner == @alex }

    assert_equal BigDecimal("0"), alex.recorded_use_aud
    assert_equal 1, alex.unrecorded_use_count
    assert_equal 2, alex.receipt_count
  end

  test "withholds ownership totals for a matched amount mismatch and an unconfirmed date" do
    transaction = transactions(:one)
    transaction.entry.update!(amount: 30, currency: "AUD", date: Date.new(2026, 8, 11))
    create_receipt(name: "Mismatched", amount: 20, transaction:)
    create_receipt(name: "Date pending", amount: 15, date: nil, suggested_date: Date.new(2026, 8, 11))

    report = build_report

    assert_equal [ :matched_amount_unconfirmed, :missing_date ], report.records.map(&:status).sort
    assert_empty report.owner_rows
    assert_equal 2, report.review_count
  end

  test "withholds duplicate receipt files from totals" do
    create_receipt(name: "First", amount: 10, file_bytes: "same file")
    create_receipt(name: "Second", amount: 10, file_bytes: "same file")

    report = build_report

    assert_equal [ :duplicate_file, :duplicate_file ], report.records.map(&:status)
    assert_empty report.owner_rows
  end

  test "does not expose property owner shares without account access" do
    member = users(:family_member)
    create_receipt(name: "Member supplies", amount: 10, user: member)

    assert_empty build_report(user: member).records
  end

  test "filters property evidence by receipt or matched expense tag" do
    tag = @family.tags.create!(name: "Tax: Review")
    tagged_receipt = create_receipt(name: "Tagged receipt", amount: 10)
    tagged_receipt.tags << tag
    transaction = transactions(:one)
    transaction.entry.update!(amount: 20, currency: "AUD", date: Date.new(2026, 8, 11))
    transaction.tags << tag
    create_receipt(name: "Tagged expense", amount: 20, transaction:)
    create_receipt(name: "Other receipt", amount: 30)

    report = build_report(tag:)

    assert_equal [ "Tagged expense", "Tagged receipt" ], report.visible_records.map { |record| record.receipt.name }.sort
    assert_equal 2, report.owner_rows.select { |row| row.owner == @alex }.sum(&:receipt_count)
  end

  private

    def build_report(user: @user, entity: nil, tag: nil)
      Family::PropertyEvidenceReport.new(family: @family, user:, start_year: 2026, entity:, tag:)
    end

    def create_receipt(name:, amount:, date: Date.new(2026, 8, 11), suggested_date: nil,
      transaction: nil, user: @user, file_bytes: nil)
      receipt = @family.receipts.new(user:, name:, property_account: @property,
        purchased_on: date, suggested_purchased_on: suggested_date,
        recorded_amount: amount, amount_currency: "AUD", tax_category_code: "rental_repairs",
        matched_transaction: transaction)
      receipt.file.attach(io: StringIO.new(file_bytes || "receipt bytes #{name}"),
        filename: "receipt.png", content_type: "image/png")
      receipt.save!
      receipt
    end
end
