require "test_helper"

class TaxEvidenceControllerTest < ActionDispatch::IntegrationTest
  setup do
    sign_in @user = users(:family_admin)
    @entity = @user.family.financial_entities.create!(name: "Tax activity", kind: "business")
    transactions(:one).update!(financial_entity: @entity, tax_category_code: "business_other")
    transactions(:one).entry.update!(date: Date.new(2026, 8, 10))
  end

  test "shows the July to June tax evidence view with links to the underlying transaction" do
    get tax_evidence_path(financial_year: 2026, financial_entity_id: @entity.id)

    assert_response :success
    assert_select "h1", text: "Tax evidence"
    assert_select "select[name=financial_year] option[selected][value='2026']"
    assert_select "select[name=financial_entity_id] option[selected][value='#{@entity.id}']"
    assert_select "a[href='#{transaction_path(transactions(:one).entry)}']", text: "Starbucks"
    assert_select "a[href='#{tax_evidence_path(financial_year: 2026, financial_entity_id: @entity.id, tax_category_code: 'business_other')}']"
  end

  test "rejects another family's entity and invalid category" do
    other = users(:empty).family.financial_entities.create!(name: "Other", kind: "personal")

    get tax_evidence_path(financial_entity_id: other.id)
    assert_response :not_found

    get tax_evidence_path(tax_category_code: "unknown")
    assert_response :bad_request
  end

  test "opens the exact unmatched receipt from the evidence list" do
    receipt = @user.family.receipts.create!(user: @user, name: "Workshop evidence",
      purchased_on: Date.new(2026, 8, 12), financial_entity: @entity,
      tax_category_code: "business_other", recorded_amount: 20,
      file: fixture_file_upload("profile_image.png", "image/png"))
    @user.family.receipts.create!(user: @user, name: "Unrelated evidence",
      purchased_on: Date.new(2026, 8, 12), financial_entity: @entity,
      file: fixture_file_upload("profile_image.png", "image/png"))

    get tax_evidence_path(financial_year: 2026, financial_entity_id: @entity.id)
    assert_select "a[href='#{receipts_path(receipt_id: receipt.id, anchor: "receipt-#{receipt.id}")}']", text: "Workshop evidence"

    get receipts_path(receipt_id: receipt.id)
    assert_response :success
    assert_select "article#receipt-#{receipt.id}", text: /Workshop evidence/
    assert_select "#unmatched-receipts article", count: 1
  end
end
