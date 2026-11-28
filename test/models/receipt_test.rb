require "test_helper"

class ReceiptTest < ActiveSupport::TestCase
  test "a captured total needs a positive amount and supported currency" do
    user = users(:family_admin)
    receipt = user.family.receipts.new(user:, name: "Expense", recorded_amount: 12.50, amount_currency: "AUD")
    receipt.file.attach(io: StringIO.new("receipt bytes"), filename: "receipt.png", content_type: "image/png")

    assert receipt.valid?

    receipt.amount_currency = " aud "
    assert receipt.valid?
    assert_equal "AUD", receipt.amount_currency

    receipt.recorded_amount = -1
    assert_not receipt.valid?
    assert receipt.errors[:recorded_amount].present?

    receipt.recorded_amount = 12.50
    receipt.amount_currency = "NOT"
    assert_not receipt.valid?
    assert receipt.errors[:amount_currency].present?
  end

  test "a receipt cannot use another family's tag" do
    user = users(:family_admin)
    other_tag = users(:empty).family.tags.create!(name: "Private tax tag")
    receipt = user.family.receipts.new(user:, name: "Evidence", tags: [ other_tag ])
    receipt.file.attach(io: StringIO.new("receipt bytes"), filename: "receipt.png", content_type: "image/png")

    assert_not receipt.valid?
    assert receipt.errors[:tags].present?
  end
end
