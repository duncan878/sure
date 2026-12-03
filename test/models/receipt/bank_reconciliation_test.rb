require "test_helper"

class Receipt::BankReconciliationTest < ActiveSupport::TestCase
  include EntriesTestHelper

  setup do
    @user = users(:family_admin)
    @family = @user.family
    @entity = @family.financial_entities.create!(name: "Workshop", kind: "business")
    File.open(file_fixture("profile_image.png")) do |file|
      @receipt = @family.receipts.create!(
        user: @user, name: "Workshop supplies", purchased_on: Date.new(2026, 7, 8),
        recorded_amount: BigDecimal("42.35"), amount_currency: "USD", notes: "Project supplies",
        gst_shown_amount_aud: BigDecimal("3.85"), deductible_use_percentage: 75,
        tax_category_code: "business_repairs",
        financial_entity: @entity, tags: [ tags(:two) ],
        file: { io: file, filename: "receipt.png", content_type: "image/png" }
      )
    end
    @source_entry = accounts(:depository).entries.new(
      name: @receipt.name, date: @receipt.purchased_on, amount: @receipt.recorded_amount,
      currency: "USD", notes: @receipt.notes, entryable: Transaction.new
    )
    assert @receipt.create_manual_expense(@source_entry)
    @source_entry.transaction.update!(category: categories(:food_and_drink), tags: [ tags(:one), tags(:two) ])
    @bank_entry = create_transaction(
      account: accounts(:connected), name: "BANK PURCHASE", date: Date.new(2026, 7, 10),
      amount: BigDecimal("42.35"), currency: "USD", notes: "Bank memo",
      external_id: "bank-payment-1", source: "plaid"
    )
  end

  test "reconciles with imported payment and retains an excluded zero-value manual audit" do
    original_bytes = @receipt.file.download
    relevant_entries = Entry.where(id: [ @source_entry.id, @bank_entry.id ], excluded: false)
    assert_equal BigDecimal("84.70"), relevant_entries.sum(:amount)
    reconciliation = Receipt::BankReconciliation.new(receipt: @receipt, user: @user)
    assert reconciliation.eligible?
    assert_includes reconciliation.candidates, @bank_entry

    assert_no_difference [ "Entry.count", "Transaction.count", "Receipt.count" ] do
      reconciliation.reconcile!(@bank_entry)
    end

    assert_equal @bank_entry.transaction, @receipt.reload.matched_transaction
    assert_equal original_bytes, @receipt.file.download
    assert_equal BigDecimal("3.85"), @receipt.gst_shown_amount_aud
    assert_equal BigDecimal("75"), @receipt.deductible_use_percentage
    assert_equal "business_repairs", @bank_entry.transaction.reload.tax_category_code
    assert_equal @entity, @bank_entry.transaction.reload.financial_entity
    assert @bank_entry.transaction.locked?(:financial_entity_id)
    assert_equal categories(:food_and_drink), @bank_entry.transaction.category
    assert_equal BigDecimal("75"), @bank_entry.transaction.deductible_use_percentage
    assert_includes @bank_entry.transaction.tags, tags(:one)
    assert_includes @bank_entry.transaction.tags, tags(:two)
    assert_equal "Bank memo\n\nProject supplies", @bank_entry.reload.notes
    assert_equal BigDecimal("0"), @source_entry.reload.amount
    assert @source_entry.excluded?
    assert_equal BigDecimal("42.35"), relevant_entries.sum(:amount)
    assert_equal "42.35", @source_entry.transaction.reload.extra.dig("receipt_reconciliation", "original_amount")
    assert @receipt.reconciled_manual_expense?
    assert_not reconciliation.eligible?
  end

  test "keeps a different bank tax category for manual review" do
    @bank_entry.transaction.update!(tax_category_code: "rental_repairs")

    reconciliation = Receipt::BankReconciliation.new(receipt: @receipt, user: @user)
    assert_raises(Receipt::BankReconciliation::ConflictingAllocation) { reconciliation.reconcile!(@bank_entry) }

    assert_equal @source_entry.transaction, @receipt.reload.matched_transaction
    assert_equal "business_repairs", @source_entry.transaction.tax_category_code
    assert_equal "rental_repairs", @bank_entry.transaction.reload.tax_category_code
    assert @receipt.file.attached?
  end

  test "keeps a different bank deductible-use percentage for manual review" do
    @bank_entry.transaction.update!(deductible_use_percentage: 50)

    reconciliation = Receipt::BankReconciliation.new(receipt: @receipt, user: @user)
    assert_raises(Receipt::BankReconciliation::ConflictingAllocation) { reconciliation.reconcile!(@bank_entry) }

    assert_equal @source_entry.transaction, @receipt.reload.matched_transaction
    assert_equal BigDecimal("75"), @source_entry.transaction.deductible_use_percentage
    assert_equal BigDecimal("50"), @bank_entry.transaction.reload.deductible_use_percentage
  end

  test "rejects mismatched amounts and conflicting allocations without changing evidence" do
    reconciliation = Receipt::BankReconciliation.new(receipt: @receipt, user: @user)
    @bank_entry.update!(amount: BigDecimal("52.35"))
    assert_not_includes reconciliation.candidates, @bank_entry
    assert_raises(Receipt::BankReconciliation::NotEligible) { reconciliation.reconcile!(@bank_entry) }

    @bank_entry.update!(amount: BigDecimal("42.35"))
    other_entity = @family.financial_entities.create!(name: "Household", kind: "household")
    @bank_entry.transaction.update!(financial_entity: other_entity)
    assert_raises(Receipt::BankReconciliation::ConflictingAllocation) { reconciliation.reconcile!(@bank_entry) }

    assert_equal @source_entry.transaction, @receipt.reload.matched_transaction
    assert_equal BigDecimal("42.35"), @source_entry.reload.amount
    assert_not @source_entry.excluded?
    assert @receipt.file.attached?
  end

  test "does not offer a source with additional evidence for automatic reconciliation" do
    File.open(file_fixture("profile_image.png")) do |file|
      @source_entry.transaction.attachments.attach(io: file, filename: "extra.png", content_type: "image/png")
    end
    reconciliation = Receipt::BankReconciliation.new(receipt: @receipt, user: @user)

    assert_not reconciliation.eligible?
    assert_empty reconciliation.candidates
    assert_raises(Receipt::BankReconciliation::NotEligible) { reconciliation.reconcile!(@bank_entry) }
    assert_equal @source_entry.transaction, @receipt.reload.matched_transaction
  end

  test "rejects an imported payment in a read-only account" do
    member = users(:family_member)
    @receipt.update!(user: member)
    @bank_entry.update!(account: accounts(:credit_card))
    reconciliation = Receipt::BankReconciliation.new(receipt: @receipt, user: member)

    assert reconciliation.eligible?
    assert_not_includes reconciliation.candidates, @bank_entry
    assert_raises(Receipt::BankReconciliation::NotEligible) { reconciliation.reconcile!(@bank_entry) }
    assert_equal @source_entry.transaction, @receipt.reload.matched_transaction
  end

  test "waits for an imported payment to post before reconciling" do
    @bank_entry.transaction.update!(extra: { "plaid" => { "pending" => true } })
    reconciliation = Receipt::BankReconciliation.new(receipt: @receipt, user: @user)

    assert_not_includes reconciliation.candidates, @bank_entry
    assert_raises(Receipt::BankReconciliation::NotEligible) { reconciliation.reconcile!(@bank_entry) }
    assert_equal @source_entry.transaction, @receipt.reload.matched_transaction
  end
end
