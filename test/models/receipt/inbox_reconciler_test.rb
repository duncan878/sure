require "test_helper"

class Receipt::InboxReconcilerTest < ActiveSupport::TestCase
  include EntriesTestHelper

  setup do
    @user = users(:family_admin)
    @account = accounts(:depository)
    @date = Date.new(2026, 7, 12)
  end

  test "matches a confirmed receipt when its bank transaction arrives later" do
    business = @user.family.financial_entities.create!(name: "BallCraft", kind: "business")
    category = categories(:food_and_drink)
    receipt = create_receipt(user: @user, financial_entity: business, category:)
    entry = create_transaction(account: @account, name: "BUNNINGS-WAREHOUSE", date: @date + 2.days,
      amount: 27.45, currency: "USD")
    original_bytes = receipt.file.download

    assert_equal 1, Receipt::InboxReconciler.call(@user.family)
    assert_equal entry.transaction, receipt.reload.matched_transaction
    assert_equal business, entry.transaction.reload.financial_entity
    assert_equal category, entry.transaction.category
    assert_equal original_bytes, receipt.file.download
    assert_equal 0, Receipt::InboxReconciler.call(@user.family)
  end

  test "does not match a receipt to an account its uploader cannot annotate" do
    receipt = create_receipt(user: users(:family_member))
    create_transaction(account: accounts(:credit_card), name: "Bunnings Warehouse", date: @date,
      amount: 27.45, currency: "USD")

    assert_equal 0, Receipt::InboxReconciler.call(@user.family)
    assert_nil receipt.reload.transaction_id
  end

  private

    def create_receipt(user:, financial_entity: nil, category: nil)
      receipt = user.family.receipts.new(user:, name: "Bunnings Warehouse", financial_entity:, category:,
        purchased_on: @date, recorded_amount: 27.45, amount_currency: "USD")
      receipt.file.attach(io: StringIO.new("synthetic receipt bytes"), filename: "receipt.png", content_type: "image/png")
      receipt.save!
      receipt
    end
end
