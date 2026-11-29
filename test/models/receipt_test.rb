require "test_helper"

class ReceiptTest < ActiveSupport::TestCase
  test "a receipt category must belong to its family" do
    user = users(:family_admin)
    foreign_category = users(:empty).family.categories.create!(name: "Private category")
    receipt = user.family.receipts.new(user:, name: "Evidence", category: foreign_category)
    receipt.file.attach(io: StringIO.new("receipt bytes"), filename: "receipt.png", content_type: "image/png")

    assert_not receipt.valid?
    assert receipt.errors[:category].present?
  end

  test "removing a category keeps the original receipt and file" do
    user = users(:family_admin)
    category = user.family.categories.create!(name: "Temporary category")
    receipt = user.family.receipts.new(user:, name: "Evidence", category:)
    receipt.file.attach(io: StringIO.new("receipt bytes"), filename: "receipt.png", content_type: "image/png")
    receipt.save!

    category.destroy!

    assert_nil receipt.reload.category_id
    assert_equal "receipt bytes", receipt.file.download
  end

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

  test "printed GST and estimated deductible use remain review facts" do
    user = users(:family_admin)
    receipt = user.family.receipts.new(user:, name: "Mixed-use supplies", recorded_amount: 110,
      amount_currency: "AUD", gst_shown_amount_aud: 10, deductible_use_percentage: 75)
    receipt.file.attach(io: StringIO.new("receipt bytes"), filename: "receipt.png", content_type: "image/png")

    assert receipt.valid?
    receipt.gst_shown_amount_aud = -0.01
    assert_not receipt.valid?
    assert receipt.errors[:gst_shown_amount_aud].present?

    receipt.gst_shown_amount_aud = 111
    assert_not receipt.valid?
    assert receipt.errors[:gst_shown_amount_aud].present?

    receipt.gst_shown_amount_aud = 0
    receipt.deductible_use_percentage = 101
    assert_not receipt.valid?
    assert receipt.errors[:deductible_use_percentage].present?

    receipt.deductible_use_percentage = 0
    assert receipt.valid?
  end
end
