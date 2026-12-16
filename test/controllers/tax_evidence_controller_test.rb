require "test_helper"

class TaxEvidenceControllerTest < ActionDispatch::IntegrationTest
  setup do
    sign_in @user = users(:family_admin)
    @entity = @user.family.financial_entities.create!(name: "Tax activity", kind: "business")
    transactions(:one).update!(financial_entity: @entity, tax_category_code: "business_other", deductible_use_percentage: 75)
    transactions(:one).entry.update!(date: Date.new(2026, 8, 10))
  end

  test "shows the July to June tax evidence view with links to the underlying transaction" do
    get tax_evidence_path(financial_year: 2026, financial_entity_id: @entity.id)

    assert_response :success
    assert_select "h1", text: "Tax evidence"
    assert_select "select[name=financial_year] option[selected][value='2026']"
    assert_select "select[name=financial_entity_id] option[selected][value='#{@entity.id}']"
    assert_select "a[href='#{transaction_path(transactions(:one).entry)}']", text: "Starbucks"
    assert_select "td", text: "75%"
    assert_select "a[href='#{tax_evidence_path(financial_year: 2026, financial_entity_id: @entity.id, tax_category_code: 'business_other')}']"
  end

  test "opens receipt capture with the selected year, entity and category" do
    context = { financial_year: 2026, financial_entity_id: @entity.id, tax_category_code: "business_other" }
    intake = { financial_year: 2026, entity_id: @entity.id, new_tax_category_code: "business_other" }

    get tax_evidence_path(context)
    assert_select "a[href='#{receipts_path(intake)}']", text: "Upload evidence for this selection"
    assert_select "a[href='#{tax_documents_path(context)}']", text: "Upload a tax document"

    get receipts_path(intake)
    assert_response :success
    assert_select "select[name='receipt[tax_category_code]'] option[selected][value='business_other']"
    assert_select "select[name='receipt[financial_entity_id]'] option[selected][value='#{@entity.id}']"
    assert_select "select[name=financial_year] option[selected][value='2026']"
  end

  test "downloads a private evidence package for the selected tax context" do
    tag = @user.family.tags.create!(name: "Tax: Review")
    transactions(:one).tags << tag
    context = { financial_year: 2026, financial_entity_id: @entity.id,
      tax_category_code: "business_other", tag_id: tag.id }

    get tax_evidence_path(context)
    assert_select "a[href='#{download_tax_evidence_path(context)}']", text: "Download accountant evidence"

    get download_tax_evidence_path(context)
    assert_response :success
    assert_equal "application/zip", response.media_type
    assert_match(/no-store/, response.headers.fetch("Cache-Control"))
    Zip::File.open_buffer(response.body) do |zipfile|
      rows = CSV.parse(zipfile.read("transactions.csv"), headers: true)
      assert_equal [ transactions(:one).id ], rows.map { |row| row.fetch("transaction_id") }
    end

    foreign_entity = users(:empty).family.financial_entities.create!(name: "Other", kind: "personal")
    get download_tax_evidence_path(financial_entity_id: foreign_entity.id)
    assert_response :not_found
    get download_tax_evidence_path(tax_category_code: "unknown")
    assert_response :bad_request
  end

  test "links a document-only category from the tax evidence summary" do
    document = @user.family.tax_documents.create!(user: @user, name: "Income statement",
      financial_year: 2026, financial_entity: @entity, tax_category_code: "employment_income",
      file: { io: StringIO.new("statement"), filename: "statement.pdf", content_type: "application/pdf" })

    get tax_evidence_path(financial_year: 2026, financial_entity_id: @entity.id)

    assert_response :success
    assert_select "th", text: "Documents"
    assert_select "a[href='#{tax_documents_path(financial_year: 2026, financial_entity_id: @entity.id,
      tax_category_code: "employment_income")}']", text: "1"

    get tax_documents_path(financial_year: 2026, financial_entity_id: @entity.id,
      tax_category_code: "employment_income")
    assert_select "#tax-document-#{document.id}", text: /Income statement/
  end

  test "keeps the review tag when opening categorized tax documents" do
    review = @user.family.tags.create!(name: "Tax: Review")
    document = @user.family.tax_documents.create!(user: @user, name: "Review statement",
      financial_year: 2026, financial_entity: @entity, tax_category_code: "employment_income",
      file: { io: StringIO.new("statement"), filename: "statement.pdf", content_type: "application/pdf" })
    document.tags << review

    get tax_evidence_path(financial_year: 2026, financial_entity_id: @entity.id, tag_id: review.id)

    assert_response :success
    assert_select "a[href='#{tax_documents_path(financial_year: 2026, financial_entity_id: @entity.id,
      tax_category_code: "employment_income", tag_id: review.id)}']", text: "1"
  end

  test "rejects another family's entity and invalid category" do
    other = users(:empty).family.financial_entities.create!(name: "Other", kind: "personal")

    get tax_evidence_path(financial_entity_id: other.id)
    assert_response :not_found

    get tax_evidence_path(tax_category_code: "unknown")
    assert_response :bad_request

    other_tag = users(:empty).family.tags.create!(name: "Other review")
    get tax_evidence_path(tag_id: other_tag.id)
    assert_response :not_found
  end

  test "shows the selected review tag and keeps it in category links" do
    tag = @user.family.tags.create!(name: "Tax: Review")
    transactions(:one).tags << tag

    get tax_evidence_path(financial_year: 2026, financial_entity_id: @entity.id, tag_id: tag.id)

    assert_response :success
    assert_select "select[name=tag_id] option[selected][value='#{tag.id}']", text: "Tax: Review"
    assert_select "a[href='#{tax_evidence_path(financial_year: 2026, financial_entity_id: @entity.id,
      tax_category_code: 'business_other', tag_id: tag.id)}']"
  end

  test "opens the exact unmatched receipt from the evidence list" do
    receipt = @user.family.receipts.create!(user: @user, name: "Workshop evidence",
      purchased_on: Date.new(2026, 8, 12), financial_entity: @entity,
      tax_category_code: "business_other", recorded_amount: 20, deductible_use_percentage: 60,
      file: fixture_file_upload("profile_image.png", "image/png"))
    @user.family.receipts.create!(user: @user, name: "Unrelated evidence",
      purchased_on: Date.new(2026, 8, 12), financial_entity: @entity,
      file: fixture_file_upload("profile_image.png", "image/png"))

    get tax_evidence_path(financial_year: 2026, financial_entity_id: @entity.id)
    assert_select "a[href='#{receipts_path(receipt_id: receipt.id, anchor: "receipt-#{receipt.id}")}']", text: "Workshop evidence"
    assert_select "td", text: "60%"

    get receipts_path(receipt_id: receipt.id)
    assert_response :success
    assert_select "article#receipt-#{receipt.id}", text: /Workshop evidence/
    assert_select "#unmatched-receipts article", count: 1
  end

  test "filters unmatched receipts needing details while keeping direct receipt links" do
    complete = @user.family.receipts.create!(user: @user, name: "Complete receipt",
      purchased_on: Date.new(2026, 8, 12), financial_entity: @entity,
      tax_category_code: "business_other", recorded_amount: 20,
      file: fixture_file_upload("profile_image.png", "image/png"))
    missing = @user.family.receipts.create!(user: @user, name: "Unconfirmed receipt",
      suggested_purchased_on: Date.new(2026, 8, 12), financial_entity: @entity,
      tax_category_code: "business_other",
      file: fixture_file_upload("profile_image.png", "image/png"))

    get tax_evidence_path(financial_year: 2026, financial_entity_id: @entity.id,
      receipt_review: "needs_details")

    assert_response :success
    assert_select "#unmatched-receipts h2", text: "Unmatched receipts (1)"
    assert_select "#unmatched-receipts a[href='#{receipts_path(receipt_id: missing.id, anchor: "receipt-#{missing.id}")}']",
      text: "Unconfirmed receipt"
    assert_select "#unmatched-receipts a[href='#{receipts_path(receipt_id: complete.id, anchor: "receipt-#{complete.id}")}']", count: 0
    assert_select "#unmatched-receipts td", text: /Purchase date and Receipt amount/
    assert_select "#unmatched-receipts td", text: /OCR suggestion/
  end

  test "shows gross legal-owner shares separately from activity totals" do
    property = accounts(:property)
    owner = @user.family.financial_entities.create!(name: "Property owner", kind: "personal")
    @user.family.property_ownership_periods.create!(property_account: property, financial_entity: owner,
      share_bps: 10_000, start_on: Date.new(2026, 7, 1))
    receipt = @user.family.receipts.create!(user: @user, name: "House supplies",
      property_account: property, purchased_on: Date.new(2026, 8, 12),
      recorded_amount: 25, amount_currency: "AUD", tax_category_code: "rental_repairs", deductible_use_percentage: 40,
      file: fixture_file_upload("profile_image.png", "image/png"))

    get tax_evidence_path(financial_year: 2026, financial_entity_id: owner.id)

    assert_response :success
    assert_select "h2", text: "Property ownership reference"
    assert_select "li", text: /Property owner: 100% · [A-Z]*\$25\.00/
    assert_select "li", text: /At recorded use: [A-Z]*\$10\.00/
    assert_select "a[href='#{receipts_path(receipt_id: receipt.id, anchor: "receipt-#{receipt.id}")}']", text: "House supplies"

    get receipts_path(receipt_id: receipt.id)
    assert_response :success
    assert_select "article#receipt-#{receipt.id}", text: /At recorded use: AUD \$10\.00/
  end

  test "shows a directly linked property transaction for its legal owner" do
    property = accounts(:property)
    owner = @user.family.financial_entities.create!(name: "House owner", kind: "personal")
    @user.family.property_ownership_periods.create!(property_account: property, financial_entity: owner,
      share_bps: 10_000, start_on: Date.new(2026, 7, 1))
    transaction = transactions(:one)
    transaction.entry.update!(date: Date.new(2026, 8, 12), amount: 25, currency: "AUD")
    transaction.update!(property_account: property, tax_category_code: "rental_repairs",
      deductible_use_percentage: 40)

    get tax_evidence_path(financial_year: 2026, financial_entity_id: owner.id)

    assert_response :success
    assert_select "h3", text: /Transactions linked to a property without a property receipt/
    assert_select "a[href='#{transaction_path(transaction.entry)}']", text: transaction.entry.name
    assert_select "li", text: /House owner: 100% · [A-Z]*\$25\.00/
    assert_select "li", text: /At recorded use: [A-Z]*\$10\.00/
    assert_select "td", text: /Add a receipt or supporting attachment/
  end

  test "links sole trader activity only from its individual tax evidence view" do
    owner = @user.family.financial_entities.create!(name: "Individual", kind: "personal")
    other_person = @user.family.financial_entities.create!(name: "Other individual", kind: "personal")
    @entity.update!(sole_trader_tax_owner: owner)

    get tax_evidence_path(financial_year: 2026, financial_entity_id: owner.id)

    assert_response :success
    assert_select "section#linked-sole-traders" do
      assert_select "a[href='#{tax_evidence_path(financial_year: 2026, financial_entity_id: @entity.id)}']",
        text: @entity.name
      assert_select "p", text: "Recorded net activity"
      assert_select ".privacy-sensitive", count: 3
    end

    get tax_evidence_path(financial_year: 2026, financial_entity_id: other_person.id)
    assert_select "section#linked-sole-traders", count: 0

    get tax_evidence_path(financial_year: 2026, financial_entity_id: @entity.id)
    assert_select "section#linked-sole-traders", count: 0
  end
end
