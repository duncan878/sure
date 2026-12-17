require "test_helper"

class Family::TaxEvidenceReportTest < ActiveSupport::TestCase
  setup do
    @user = users(:family_admin)
    @family = @user.family
    @entity = @family.financial_entities.create!(name: "Tax activity", kind: "business")
    @transaction = transactions(:one)
    @transaction.update!(financial_entity: @entity, tax_category_code: "business_other")
    @transaction.entry.update!(date: Date.new(2026, 8, 10))
  end

  test "separates classified transactions from unmatched receipts without counting a matched receipt twice" do
    create_receipt(name: "Unmatched", date: Date.new(2026, 8, 11), amount: 100)
    create_receipt(name: "Matched", date: Date.new(2026, 8, 10), amount: 10,
      transaction: @transaction)
    create_receipt(name: "Prior year", date: Date.new(2026, 6, 30), amount: 200)

    report = Family::TaxEvidenceReport.new(family: @family, user: @user, start_year: 2026, entity: @entity)
    row = report.rows.find { |item| item.code == "business_other" }

    assert_equal 1, row.transaction_count
    assert_equal 1, row.receipt_count
    assert_equal 100, row.receipt_aud
    assert_equal 0, row.transaction_aud
    assert_equal 1, row.transaction_unconverted_count
    assert_equal [ "Unmatched" ], report.filtered_unmatched_receipts("business_other").map(&:name)
  end

  test "treats missing and non-AUD receipt amounts as uncounted" do
    create_receipt(name: "No amount", date: Date.new(2026, 8, 11))
    create_receipt(name: "Foreign amount", date: Date.new(2026, 8, 12), amount: 40, currency: "USD")

    report = Family::TaxEvidenceReport.new(family: @family, user: @user, start_year: 2026, entity: @entity)
    row = report.rows.find { |item| item.code == "business_other" }

    assert_equal 2, row.receipt_count
    assert_equal 0, row.receipt_aud
    assert_equal 2, row.receipt_uncounted_count
  end

  test "keeps unclassified transfer legs out of the review list" do
    transfer = transactions(:transfer_out)
    transfer.entry.update!(date: Date.new(2026, 8, 12))
    transfer.update!(financial_entity: @entity, transfer: transfers(:one))
    report = Family::TaxEvidenceReport.new(family: @family, user: @user, start_year: 2026, entity: @entity)

    assert_not_includes report.filtered_transactions("unclassified"), transfer
    transfer.update!(tax_category_code: "business_interest")
    assert_includes report.filtered_transactions("business_interest"), transfer
  end

  test "filters review evidence by a tag on the expense or its matched receipt" do
    tag = @family.tags.create!(name: "Tax: Review")
    matched = create_receipt(name: "Matched evidence", date: Date.new(2026, 8, 10),
      amount: 10, transaction: @transaction)
    matched.tags << tag
    unmatched = create_receipt(name: "Unmatched evidence", date: Date.new(2026, 8, 11), amount: 100)
    unmatched.tags << tag
    create_receipt(name: "Other evidence", date: Date.new(2026, 8, 12), amount: 200)

    report = Family::TaxEvidenceReport.new(family: @family, user: @user, start_year: 2026, tag:)
    row = report.rows.find { |item| item.code == "business_other" }

    assert_equal 1, row.transaction_count
    assert_equal 1, row.receipt_count
    assert_equal [ @transaction ], report.filtered_transactions("business_other").to_a
    assert_equal [ unmatched ], report.filtered_unmatched_receipts("business_other").to_a
  end

  test "finds unmatched receipts whose core tax details still need confirmation" do
    complete = create_receipt(name: "Complete", date: Date.new(2026, 8, 11), amount: 40)
    missing = create_receipt(name: "Needs review", date: Date.new(2026, 8, 12))
    missing.update!(purchased_on: nil, suggested_purchased_on: Date.new(2026, 8, 12),
      financial_entity: nil, tax_category_code: nil)
    matched = create_receipt(name: "Matched", date: Date.new(2026, 8, 10),
      transaction: @transaction)

    report = Family::TaxEvidenceReport.new(family: @family, user: @user, start_year: 2026)

    assert_equal [ missing ], report.filtered_unmatched_receipts(nil, needs_details: true).to_a
    assert_equal [ :purchase_date, :amount, :tax_category, :activity_entity ], missing.missing_tax_evidence_details
    assert_empty complete.missing_tax_evidence_details
    assert_not_includes report.filtered_unmatched_receipts(nil, needs_details: true), matched
  end

  test "does not accept another family's user or entity" do
    other_user = users(:empty)
    other_entity = other_user.family.financial_entities.create!(name: "Other", kind: "personal")

    assert_raises(ArgumentError) do
      Family::TaxEvidenceReport.new(family: @family, user: other_user, start_year: 2026)
    end
    assert_raises(ArgumentError) do
      Family::TaxEvidenceReport.new(family: @family, user: @user, start_year: 2026, entity: other_entity)
    end
    other_tag = other_user.family.tags.create!(name: "Other review")
    assert_raises(ArgumentError) do
      Family::TaxEvidenceReport.new(family: @family, user: @user, start_year: 2026, tag: other_tag)
    end
  end

  test "includes only visible tax documents for the selected year and entity" do
    create_document(@user, financial_year: 2026, entity: @entity)
    create_document(users(:family_member), financial_year: 2026, entity: @entity)
    create_document(@user, financial_year: 2025, entity: @entity)
    other_entity = @family.financial_entities.create!(name: "Other activity", kind: "personal")
    create_document(@user, financial_year: 2026, entity: other_entity)
    foreign_user = users(:empty)
    foreign_entity = foreign_user.family.financial_entities.create!(name: "Foreign", kind: "personal")
    create_document(foreign_user, financial_year: 2026, entity: foreign_entity)

    report = Family::TaxEvidenceReport.new(family: @family, user: @user, start_year: 2026, entity: @entity)
    row = report.rows.find { |item| item.code == "employment_income" }

    assert_equal 1, row.document_count
    assert_equal 0, row.transaction_count
    assert_equal 0, row.receipt_count

    tag = @family.tags.create!(name: "Tax: Review")
    tagged_report = Family::TaxEvidenceReport.new(family: @family, user: @user, start_year: 2026,
      entity: @entity, tag:)
    assert_nil tagged_report.rows.find { |item| item.code == "employment_income" }
  end

  private

    def create_receipt(name:, date:, amount: nil, currency: "AUD", transaction: nil)
      receipt = @family.receipts.new(user: @user, name:, purchased_on: date,
        financial_entity: @entity, matched_transaction: transaction, tax_category_code: "business_other",
        recorded_amount: amount, amount_currency: currency)
      receipt.file.attach(io: StringIO.new("receipt bytes"), filename: "receipt.png", content_type: "image/png")
      receipt.save!
      receipt
    end

    def create_document(user, financial_year:, entity:)
      user.family.tax_documents.create!(user:, name: "Income statement", financial_year:,
        financial_entity: entity, tax_category_code: "employment_income",
        file: { io: StringIO.new("statement"), filename: "statement.pdf", content_type: "application/pdf" })
    end
end
