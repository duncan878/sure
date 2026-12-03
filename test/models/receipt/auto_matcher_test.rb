require "test_helper"

class Receipt::AutoMatcherTest < ActiveSupport::TestCase
  include EntriesTestHelper

  setup do
    @user = users(:family_admin)
    @account = accounts(:depository)
    @date = Date.new(2026, 7, 12)
  end

  test "links a unique confirmed expense and carries its activity entity without changing account ownership" do
    owner = @user.family.financial_entities.create!(name: "Alex", kind: "personal")
    business = @user.family.financial_entities.create!(name: "Workshop", kind: "business")
    @account.update!(financial_entity: owner, owner_financial_entity: owner)
    entry = create_transaction(account: @account, name: "BUNNINGS-WAREHOUSE", date: @date + 2.days,
      amount: 27.45, currency: "USD")
    receipt = create_receipt(name: "Bunnings Warehouse", financial_entity: business)
    original_bytes = receipt.file.download

    assert Receipt::AutoMatcher.call(receipt, entries: annotatable_entries, user: @user)

    assert_equal entry.transaction, receipt.reload.matched_transaction
    assert_equal business, entry.transaction.reload.financial_entity
    assert_equal owner, @account.reload.owner_financial_entity
    assert_equal original_bytes, receipt.file.download
  end

  test "leaves ambiguous and unconfirmed receipts in the inbox" do
    2.times do
      create_transaction(account: @account, name: "Bunnings Warehouse", date: @date,
        amount: 27.45, currency: "USD")
    end
    receipt = create_receipt

    assert_not Receipt::AutoMatcher.call(receipt, entries: annotatable_entries, user: @user)
    assert_nil receipt.reload.transaction_id

    receipt.update!(purchased_on: nil, recorded_amount: nil,
      suggested_purchased_on: @date, suggested_amount: 27.45)
    assert_not Receipt::AutoMatcher.call(receipt, entries: annotatable_entries, user: @user)
    assert_nil receipt.reload.transaction_id
  end

  test "does not reuse a transaction already claimed by another receipt" do
    entry = create_transaction(account: @account, name: "Bunnings Warehouse", date: @date,
      amount: 27.45, currency: "USD")
    first = create_receipt

    assert Receipt::AutoMatcher.call(first, entries: annotatable_entries, user: @user)
    second = create_receipt
    assert_not Receipt::AutoMatcher.call(second, entries: annotatable_entries, user: @user)
    assert_equal entry.transaction, first.reload.matched_transaction
    assert_nil second.reload.transaction_id
  end

  test "leaves duplicate confirmed receipts for manual review" do
    create_transaction(account: @account, name: "Bunnings Warehouse", date: @date,
      amount: 27.45, currency: "USD")
    first = create_receipt
    second = create_receipt

    assert_not Receipt::AutoMatcher.call(first, entries: annotatable_entries, user: @user)
    assert_not Receipt::AutoMatcher.call(second, entries: annotatable_entries, user: @user)
    assert_nil first.reload.transaction_id
    assert_nil second.reload.transaction_id
  end

  test "does not use OCR suggestions or filename as confirmed matching details" do
    create_transaction(account: @account, name: "Bunnings Warehouse", date: @date,
      amount: 27.45, currency: "USD")
    receipt = create_receipt(name: "receipt.png")
    receipt.update!(suggested_name: "Bunnings Warehouse")

    assert_not Receipt::AutoMatcher.call(receipt, entries: annotatable_entries, user: @user)
    assert_nil receipt.reload.transaction_id
  end

  test "requires the same amount and currency within three days" do
    create_transaction(account: @account, name: "Bunnings Warehouse", date: @date,
      amount: 27.46, currency: "USD")
    create_transaction(account: @account, name: "Bunnings Warehouse", date: @date,
      amount: 27.45, currency: "AUD")
    create_transaction(account: @account, name: "Bunnings Warehouse", date: @date + 4.days,
      amount: 27.45, currency: "USD")
    receipt = create_receipt

    assert_not Receipt::AutoMatcher.call(receipt, entries: annotatable_entries, user: @user)
    assert_nil receipt.reload.transaction_id
  end

  test "leaves conflicting entity allocations for manual review" do
    household = @user.family.financial_entities.create!(name: "Household", kind: "household")
    business = @user.family.financial_entities.create!(name: "Workshop", kind: "business")
    entry = create_transaction(account: @account, name: "Bunnings Warehouse", date: @date,
      amount: 27.45, currency: "USD")
    entry.transaction.update!(financial_entity: household)
    receipt = create_receipt(financial_entity: business)

    assert_not Receipt::AutoMatcher.call(receipt, entries: annotatable_entries, user: @user)
    assert_nil receipt.reload.transaction_id
    assert_equal household, entry.transaction.reload.financial_entity
  end

  test "leaves conflicting deductible-use percentages for manual review" do
    entry = create_transaction(account: @account, name: "Bunnings Warehouse", date: @date,
      amount: 27.45, currency: "USD")
    entry.transaction.update!(deductible_use_percentage: 50)
    receipt = create_receipt
    receipt.update!(deductible_use_percentage: 75)

    assert_not Receipt::AutoMatcher.call(receipt, entries: annotatable_entries, user: @user)
    assert_nil receipt.reload.transaction_id
    assert_equal BigDecimal("50"), entry.transaction.reload.deductible_use_percentage
  end

  test "leaves a manually classified transaction and conflicting receipt in the inbox" do
    entry = create_transaction(account: @account, name: "Bunnings Warehouse", date: @date,
      amount: 27.45, currency: "USD")
    entry.transaction.update!(category: categories(:food_and_drink))
    entry.transaction.lock_attr!(:category_id)
    receipt = create_receipt
    receipt.update!(category: categories(:income))

    assert_not Receipt::AutoMatcher.call(receipt, entries: annotatable_entries, user: @user)
    assert_nil receipt.reload.transaction_id
    assert_equal categories(:food_and_drink), entry.transaction.reload.category
  end

  test "does not link excluded entries or expenses already created from a receipt" do
    entry = create_transaction(account: @account, name: "Bunnings Warehouse", date: @date,
      amount: 27.45, currency: "USD")
    receipt = create_receipt
    entry.update!(excluded: true)

    assert_not Receipt::AutoMatcher.call(receipt, entries: annotatable_entries, user: @user)

    entry.update!(excluded: false)
    entry.transaction.update!(extra: { "created_from_receipt_id" => SecureRandom.uuid })
    assert_not Receipt::AutoMatcher.call(receipt, entries: annotatable_entries, user: @user)
    assert_nil receipt.reload.transaction_id
  end

  private

    def create_receipt(name: "Bunnings Warehouse", financial_entity: nil)
      receipt = @user.family.receipts.new(user: @user, name:, financial_entity:,
        purchased_on: @date, recorded_amount: 27.45, amount_currency: "USD")
      receipt.file.attach(io: StringIO.new("synthetic receipt bytes"), filename: "receipt.png", content_type: "image/png")
      receipt.save!
      receipt
    end

    def annotatable_entries
      @user.family.entries.joins(:account).merge(Account.annotatable_by(@user))
    end
end
