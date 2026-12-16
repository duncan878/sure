require "test_helper"

class GstReceiptEvidenceControllerTest < ActionDispatch::IntegrationTest
  setup do
    sign_in @user = users(:family_admin)
    @business = @user.family.financial_entities.create!(name: "GST activity", kind: "business")
  end

  test "shows quarter totals and receipt links without calling them BAS claims" do
    receipt = @user.family.receipts.create!(user: @user, name: "Workshop supplies",
      purchased_on: Date.new(2026, 8, 12), financial_entity: @business,
      recorded_amount: 55, amount_currency: "AUD", gst_shown_amount_aud: 5,
      file: fixture_file_upload("profile_image.png", "image/png"))

    get gst_receipt_evidence_path(financial_year: 2026, financial_entity_id: @business.id)

    assert_response :success
    assert_select "h1", text: "GST printed on receipts"
    assert_select "select[name=financial_year] option[selected][value='2026']"
    assert_select "select[name=financial_entity_id] option[selected][value='#{@business.id}']"
    assert_select "td", text: "AUD $5.00", minimum: 1
    assert_select "a[href='#{receipts_path(receipt_id: receipt.id, anchor: "receipt-#{receipt.id}")}']",
      text: "Workshop supplies"
    assert_select "p", text: /not BAS credits or claim amounts/

    get tax_evidence_path(financial_year: 2026, financial_entity_id: @business.id)
    assert_select "a[href='#{gst_receipt_evidence_path(financial_year: 2026,
      financial_entity_id: @business.id)}']", text: "GST printed on receipts"

    get gst_receipt_evidence_path(financial_year: 2026, financial_entity_id: @business.id, quarter: "1")
    assert_select "select[name=quarter] option[selected][value='1']"
    assert_select "a", text: "Workshop supplies"
  end

  test "rejects another family's entity and invalid quarter" do
    foreign_entity = users(:empty).family.financial_entities.create!(name: "Other", kind: "business")

    get gst_receipt_evidence_path(financial_entity_id: foreign_entity.id)
    assert_response :not_found
    get gst_receipt_evidence_path(quarter: "5")
    assert_response :bad_request
  end

  test "keeps OCR GST and purchase dates as suggestions until confirmed" do
    @user.family.receipts.create!(user: @user, name: "Unreviewed scan",
      suggested_purchased_on: Date.new(2026, 9, 1), suggested_gst_amount_aud: 2.5,
      file: fixture_file_upload("profile_image.png", "image/png"))

    get gst_receipt_evidence_path(financial_year: 2026, quarter: "unconfirmed")

    assert_response :success
    assert_select "a", text: "Unreviewed scan"
    assert_select "td", text: /Purchase date to confirm/
    assert_select "td", text: /Not recorded.*OCR suggestion: AUD \$2\.50/m
    assert_select "select[name=quarter] option[selected][value='unconfirmed']"
  end

  test "places a matched receipt in its transaction year and labels the date source" do
    transaction = transactions(:one)
    transaction.entry.update!(date: Date.new(2026, 8, 10))
    receipt = @user.family.receipts.create!(user: @user, name: "Later uploaded invoice",
      purchased_on: Date.new(2027, 7, 10), gst_shown_amount_aud: 2,
      matched_transaction: transaction, file: fixture_file_upload("profile_image.png", "image/png"))

    get gst_receipt_evidence_path(financial_year: 2026, quarter: "1")

    assert_response :success
    assert_select "a[href='#{receipts_path(receipt_id: receipt.id, anchor: "receipt-#{receipt.id}")}']",
      text: "Later uploaded invoice"
    assert_select "td", text: /Transaction date:/
    assert_select "td", text: /Matched to transaction/
  end
end
