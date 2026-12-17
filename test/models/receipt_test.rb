require "test_helper"

class ReceiptTest < ActiveSupport::TestCase
  test "a receipt links only to a property account in its family" do
    user = users(:family_admin)
    receipt = user.family.receipts.new(user:, name: "House supplies", property_account: accounts(:property))
    receipt.file.attach(io: StringIO.new("receipt bytes"), filename: "receipt.png", content_type: "image/png")

    assert receipt.valid?

    receipt.property_account = accounts(:depository)
    assert_not receipt.valid?
    assert receipt.errors[:property_account].present?

    receipt.property_account = users(:empty).family.accounts.create!(
      owner: users(:empty), name: "Other family property", balance: 0, currency: "AUD", accountable: Property.new)
    assert_not receipt.valid?
    assert receipt.errors[:property_account].present?
  end

  test "removing a property account leaves the receipt and original file" do
    user = users(:family_admin)
    property = user.family.accounts.create!(
      owner: user, name: "Temporary property", balance: 0, currency: "AUD", accountable: Property.new)
    receipt = user.family.receipts.new(user:, name: "House supplies", property_account: property)
    receipt.file.attach(io: StringIO.new("receipt bytes"), filename: "receipt.png", content_type: "image/png")
    receipt.save!

    property.destroy!

    assert_nil receipt.reload.property_account_id
    assert_equal "receipt bytes", receipt.file.download
  end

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

  test "a confirmed supplier ABN is normalized and checked without recording a GST claim" do
    user = users(:family_admin)
    receipt = user.family.receipts.new(user:, name: "Tax invoice", supplier_abn: "51 824 753 556")
    receipt.file.attach(io: StringIO.new("receipt bytes"), filename: "receipt.png", content_type: "image/png")

    assert receipt.valid?
    assert_equal "51824753556", receipt.supplier_abn
    receipt.supplier_abn = "51 824 753 557"
    assert_not receipt.valid?
    assert receipt.errors[:supplier_abn].present?

    receipt.supplier_abn = ""
    assert receipt.valid?
    assert_nil receipt.supplier_abn
  end

  test "accepting OCR suggestions keeps a manually confirmed supplier ABN" do
    user = users(:family_admin)
    receipt = user.family.receipts.new(user:, name: "receipt.png", supplier_abn: "51 824 753 556",
      suggested_supplier_abn: "53004085616")
    receipt.file.attach(io: StringIO.new("receipt bytes"), filename: "receipt.png", content_type: "image/png")
    receipt.save!

    assert receipt.accept_extraction_suggestions
    assert_equal "51824753556", receipt.reload.supplier_abn
  end
end
