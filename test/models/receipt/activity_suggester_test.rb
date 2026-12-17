require "test_helper"

class Receipt::ActivitySuggesterTest < ActiveSupport::TestCase
  setup do
    @user = users(:family_admin)
    @business = @user.family.financial_entities.create!(name: "Workshop", kind: "business")
    @household = @user.family.financial_entities.create!(name: "Household", kind: "household")
    @category = categories(:food_and_drink)
  end

  test "suggests only consistently recorded activity from earlier visible receipts" do
    2.times { create_receipt(financial_entity: @business, category: @category, tax_category_code: "business_repairs") }
    receipt = create_receipt(name: "receipt.png", suggested_name: "BUNNINGS WAREHOUSE")

    suggestion = Receipt::ActivitySuggester.call(receipt, user: @user)

    assert_equal @business, suggestion.financial_entity
    assert_equal @category, suggestion.category
    assert_equal "business_repairs", suggestion.tax_category_code
    assert_nil receipt.reload.financial_entity_id
  end

  test "does not suggest an entity when earlier receipts disagree" do
    create_receipt(financial_entity: @business, category: @category)
    create_receipt(financial_entity: @household, category: @category)

    suggestion = Receipt::ActivitySuggester.call(create_receipt, user: @user)

    assert_nil suggestion.financial_entity
    assert_equal @category, suggestion.category
  end

  test "uses recorded activity on matched receipts instead of their payment account" do
    transaction = transactions(:one)
    transaction.entry.account.update!(financial_entity: @household)
    transaction.update!(financial_entity: @business, category: @category, tax_category_code: "business_repairs")
    create_receipt(matched_transaction: transaction)
    create_receipt(financial_entity: @business, category: @category, tax_category_code: "business_repairs")

    suggestion = Receipt::ActivitySuggester.call(create_receipt, user: @user)

    assert_equal @business, suggestion.financial_entity
    assert_equal @category, suggestion.category
    assert_equal "business_repairs", suggestion.tax_category_code
  end

  test "does not replace an existing classification or use another member's private receipts" do
    2.times { create_receipt(user: users(:family_member), financial_entity: @business) }
    receipt = create_receipt(financial_entity: @household)

    assert_nil Receipt::ActivitySuggester.call(receipt, user: @user)

    2.times { create_receipt(financial_entity: @business, category: @category) }
    suggestion = Receipt::ActivitySuggester.call(receipt, user: @user)
    assert_nil suggestion.financial_entity
    assert_equal @category, suggestion.category
  end

  private

    def create_receipt(user: @user, name: "Bunnings Warehouse", **attributes)
      receipt = user.family.receipts.new(user:, name:, **attributes)
      receipt.file.attach(io: StringIO.new("synthetic receipt bytes"), filename: "receipt.png", content_type: "image/png")
      receipt.save!
      receipt
    end
end
