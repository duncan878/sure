require "test_helper"

class ReceiptBankReconciliationsControllerTest < ActionDispatch::IntegrationTest
  include EntriesTestHelper

  setup do
    sign_in @user = users(:family_admin)
    @receipt = @user.family.receipts.create!(
      user: @user, name: "Office expense", purchased_on: Date.new(2026, 7, 8),
      recorded_amount: BigDecimal("42.35"), amount_currency: "USD",
      file: fixture_file_upload("profile_image.png", "image/png")
    )
    @manual_entry = accounts(:depository).entries.new(
      name: "Office expense", date: Date.new(2026, 7, 8), amount: BigDecimal("42.35"),
      currency: "USD", entryable: Transaction.new
    )
    @receipt.create_manual_expense(@manual_entry)
    @bank_entry = create_transaction(
      account: accounts(:connected), name: "CARD PURCHASE", date: Date.new(2026, 7, 10),
      amount: BigDecimal("42.35"), currency: "USD", external_id: "bank-payment-2", source: "plaid"
    )
  end

  test "reviews candidates and requires explicit confirmation" do
    get receipts_path
    assert_select "a[href=?]", new_receipt_bank_reconciliation_path(@receipt), text: /Review bank match/

    get new_receipt_bank_reconciliation_path(@receipt), headers: { "Turbo-Frame" => "modal" }
    assert_response :success
    assert_select "input[type=radio][value='#{@bank_entry.id}']"

    post receipt_bank_reconciliation_path(@receipt), params: {
      bank_reconciliation: { target_entry_id: @bank_entry.id, confirmed: "0" }
    }
    assert_redirected_to new_receipt_bank_reconciliation_path(@receipt)
    assert_equal @manual_entry.transaction, @receipt.reload.matched_transaction

    post receipt_bank_reconciliation_path(@receipt), params: {
      bank_reconciliation: { target_entry_id: @bank_entry.id, confirmed: "1" }
    }
    assert_redirected_to transaction_path(@bank_entry)
    assert_equal @bank_entry.transaction, @receipt.reload.matched_transaction
    assert_equal BigDecimal("0"), @manual_entry.reload.amount

    get receipts_path
    assert_select "p", text: /Reconciled to imported payment/
    assert_select "form[action='#{receipt_path(@receipt)}'] input[name='transaction_id'][value='']", count: 0

    patch receipt_path(@receipt), params: { transaction_id: "" }
    assert_redirected_to receipts_path
    assert_equal @bank_entry.transaction, @receipt.reload.matched_transaction
  end

  test "cannot reconcile another user's receipt or an inaccessible target" do
    sign_in users(:family_member)
    get new_receipt_bank_reconciliation_path(@receipt)
    assert_response :not_found

    post receipt_bank_reconciliation_path(@receipt), params: {
      bank_reconciliation: { target_entry_id: @bank_entry.id, confirmed: "1" }
    }
    assert_response :not_found
    assert_equal @manual_entry.transaction, @receipt.reload.matched_transaction
  end
end
