require "test_helper"

class ReceiptsControllerTest < ActionDispatch::IntegrationTest
  setup do
    sign_in @user = users(:family_admin)
  end

  test "shows the capture form and unmatched inbox" do
    get receipts_path

    assert_response :success
    assert_select "input[type=file][name='receipt[file]']"
    assert_select "input[type=file][name='receipt[camera_file]'][accept='image/*'][capture='environment']"
    assert_select "form[action='#{receipts_path}'] input[name='receipt[tag_ids][]']"
    assert_select "select[name='receipt[category_id]']"
    assert_select "select[name='receipt[property_account_id]']"
    assert_select "select[name='receipt[tax_category_code]']"
    assert_select "input[name='receipt[supplier_abn]']"
    assert_select "h2", text: /Unmatched receipts/
  end

  test "applies a consistent earlier receipt classification only after confirmation" do
    business = @user.family.financial_entities.create!(name: "Workshop", kind: "business")
    2.times do
      @user.family.receipts.create!(user: @user, name: "Bunnings Warehouse", financial_entity: business,
        category: categories(:food_and_drink), tax_category_code: "business_repairs",
        file: fixture_file_upload("profile_image.png", "image/png"))
    end
    receipt = @user.family.receipts.create!(user: @user, name: "BUNNINGS WAREHOUSE",
      file: fixture_file_upload("profile_image.png", "image/png"))

    get receipts_path(receipt_id: receipt.id)
    assert_response :success
    assert_select "#receipt-#{receipt.id}", text: /Some earlier receipts with this name agree on these classifications/
    assert_select "#receipt-#{receipt.id} form[action='#{receipt_path(receipt)}'] input[name='receipt[accept_activity_suggestion]'][value='1']"
    assert_nil receipt.reload.financial_entity_id

    patch receipt_path(receipt), params: { receipt: { accept_activity_suggestion: "1", financial_entity_id: "" } }
    assert_redirected_to receipts_path
    assert_equal business, receipt.reload.financial_entity
    assert_equal categories(:food_and_drink), receipt.category
    assert_equal "business_repairs", receipt.tax_category_code
    assert receipt.file.attached?
  end

  test "links a saved receipt to a property and filters by that property" do
    property = accounts(:property)
    post receipts_path, params: { receipt: {
      name: "House supplies", property_account_id: property.id,
      file: fixture_file_upload("profile_image.png", "image/png")
    } }
    receipt = @user.family.receipts.find_by!(name: "House supplies")

    assert_equal property, receipt.property_account
    assert receipt.file.attached?

    get receipts_path(property_account_id: property.id)
    assert_response :success
    assert_select "#unmatched-receipts article", text: /Property: 123 Maybe Court/

    patch receipt_path(receipt), params: { receipt: { property_account_id: "" } }
    assert_nil receipt.reload.property_account
    assert receipt.file.attached?

    get receipts_path(property_account_id: property.id)
    assert_select "#unmatched-receipts article", count: 0
  end

  test "matching a receipt retains the transaction property and rejects a different property" do
    transaction = transactions(:one)
    property = accounts(:property)
    transaction.update!(property_account: property)
    receipt = @user.family.receipts.create!(user: @user, name: "House purchase",
      file: fixture_file_upload("profile_image.png", "image/png"))

    patch receipt_path(receipt), params: { transaction_id: transaction.id }
    assert_response :see_other
    assert_equal transaction, receipt.reload.matched_transaction
    assert_equal property, receipt.property_account

    other_property = @user.family.accounts.create!(owner: @user, name: "Other house",
      balance: 0, currency: "AUD", accountable: Property.new)
    conflicting = @user.family.receipts.create!(user: @user, name: "Other purchase", property_account: other_property,
      file: fixture_file_upload("profile_image.png", "image/png"))
    patch receipt_path(conflicting), params: { transaction_id: transaction.id }
    assert_response :see_other
    assert_nil conflicting.reload.matched_transaction
    assert_equal other_property, conflicting.property_account
    assert_equal property, transaction.reload.property_account
  end

  test "shows a gross ownership reference only for confirmed receipt facts" do
    property = accounts(:property)
    alex = @user.family.financial_entities.create!(name: "Alex", kind: "personal")
    sam = @user.family.financial_entities.create!(name: "Sam", kind: "personal")
    @user.family.property_ownership_periods.create!(property_account: property, financial_entity: alex,
      share_bps: 6000, start_on: Date.new(2026, 7, 1))
    @user.family.property_ownership_periods.create!(property_account: property, financial_entity: sam,
      share_bps: 4000, start_on: Date.new(2026, 7, 1))
    receipt = @user.family.receipts.create!(user: @user, name: "House supplies", property_account: property,
      purchased_on: Date.new(2026, 7, 2), recorded_amount: BigDecimal("10.01"), amount_currency: "AUD",
      file: fixture_file_upload("profile_image.png", "image/png"))

    get receipts_path

    assert_response :success
    assert_select "#unmatched-receipts article", text: /Alex: 60% · AUD \$6\.01/
    assert_select "#unmatched-receipts article", text: /Sam: 40% · AUD \$4\.00/
    assert_select "#unmatched-receipts article", text: /Gross shares of the confirmed AUD receipt total/

    receipt.update!(purchased_on: nil, suggested_purchased_on: Date.new(2026, 7, 2))
    get receipts_path

    assert_select "#unmatched-receipts article", text: /Confirm the purchase date to use the ownership shares/
    assert_select "#unmatched-receipts article", text: /Alex: 60% · AUD \$6\.01/, count: 0
  end

  test "does not show property owner shares when the receipt user cannot access the property account" do
    property = accounts(:property)
    owner = @user.family.financial_entities.create!(name: "Private owner", kind: "personal")
    @user.family.property_ownership_periods.create!(property_account: property, financial_entity: owner,
      share_bps: 10_000, start_on: Date.new(2026, 7, 1))
    member = users(:family_member)
    member.family.receipts.create!(user: member, name: "Member evidence", property_account: property,
      purchased_on: Date.new(2026, 7, 2), recorded_amount: 10, amount_currency: "AUD",
      file: fixture_file_upload("profile_image.png", "image/png"))

    sign_in member
    get receipts_path

    assert_select "#unmatched-receipts article", text: /Member evidence/
    assert_select "#unmatched-receipts article li", text: /Private owner/, count: 0
    assert_select "#unmatched-receipts article", text: /Property ownership reference/, count: 0
  end

  test "rejects a property outside the user's accessible accounts" do
    other_user = users(:empty)
    other_property = other_user.family.accounts.create!(
      owner: other_user, name: "Private property", balance: 0, currency: "AUD", accountable: Property.new)

    assert_no_difference "Receipt.count" do
      post receipts_path, params: { receipt: {
        property_account_id: other_property.id,
        file: fixture_file_upload("profile_image.png", "image/png")
      } }
    end
    assert_response :not_found
  end

  test "captures a camera photo without an existing transaction" do
    assert_difference "Receipt.count", 1 do
      post receipts_path, params: { receipt: {
        camera_file: fixture_file_upload("profile_image.png", "image/png")
      } }
    end

    receipt = @user.family.receipts.order(:created_at).last
    assert_redirected_to receipts_path(receipt_id: receipt.id, anchor: "receipt-#{receipt.id}")
    assert_equal "profile_image.png", receipt.name
    assert receipt.file.attached?
    assert_nil receipt.transaction_id
    assert_equal "pending", receipt.extraction_status

    follow_redirect!
    assert_select "a[href='#{receipts_path}']", text: "Show all receipts"
    assert_select "article#receipt-#{receipt.id} details[open]", count: 1
  end

  test "tax evidence category survives receipt capture and matching" do
    post receipts_path, params: { receipt: {
      name: "Workshop supplies", tax_category_code: "business_repairs", deductible_use_percentage: "75",
      file: fixture_file_upload("profile_image.png", "image/png")
    } }
    receipt = @user.family.receipts.find_by!(name: "Workshop supplies")
    transaction = transactions(:one)

    assert_equal "business_repairs", receipt.tax_category_code
    assert receipt.file.attached?

    patch receipt_path(receipt), params: { transaction_id: transaction.id }

    assert_equal transaction, receipt.reload.matched_transaction
    assert_equal "business_repairs", transaction.reload.tax_category_code
    assert_equal BigDecimal("75"), transaction.deductible_use_percentage
    assert receipt.file.attached?

    patch receipt_path(receipt), params: { receipt: { tax_category_code: "business_other", deductible_use_percentage: "60" } }
    assert_equal "business_other", receipt.reload.tax_category_code
    assert_equal "business_other", transaction.reload.tax_category_code
    assert_equal BigDecimal("60"), transaction.deductible_use_percentage
  end

  test "a conflicting deductible-use percentage keeps the receipt in the inbox" do
    receipt = @user.family.receipts.create!(user: @user, name: "Shared supplies", deductible_use_percentage: 75,
      file: fixture_file_upload("profile_image.png", "image/png"))
    transaction = transactions(:one)
    transaction.update!(deductible_use_percentage: 50)

    patch receipt_path(receipt), params: { transaction_id: transaction.id }

    assert_redirected_to receipts_path
    assert_nil receipt.reload.transaction_id
    assert_equal BigDecimal("75"), receipt.deductible_use_percentage
    assert_equal BigDecimal("50"), transaction.reload.deductible_use_percentage
  end

  test "a conflicting tax category keeps the receipt in the inbox" do
    receipt = @user.family.receipts.create!(user: @user, name: "Property supplies",
      tax_category_code: "rental_repairs", file: fixture_file_upload("profile_image.png", "image/png"))
    transaction = transactions(:one)
    transaction.update!(tax_category_code: "business_repairs")

    patch receipt_path(receipt), params: { transaction_id: transaction.id }

    assert_redirected_to receipts_path
    assert_nil receipt.reload.transaction_id
    assert_equal "rental_repairs", receipt.tax_category_code
    assert_equal "business_repairs", transaction.reload.tax_category_code
    assert receipt.file.attached?
  end

  test "flags matching uploaded files for review within the visible receipt scope" do
    original = @user.family.receipts.create!(user: @user, name: "Workshop invoice",
      file: fixture_file_upload("profile_image.png", "image/png"))
    repeat = @user.family.receipts.create!(user: @user, name: "Second upload",
      matched_transaction: transactions(:one), file: fixture_file_upload("profile_image.png", "image/png"))
    @user.family.receipts.create!(user: @user, name: "Workshop invoice",
      file: fixture_file_upload("square-placeholder.png", "image/png"))
    other_user = users(:empty)
    foreign = other_user.family.receipts.create!(user: other_user, name: "Private upload",
      file: fixture_file_upload("profile_image.png", "image/png"))

    get receipts_path

    assert_response :success
    assert_select "#unmatched-receipts article", text: /Possible duplicate upload: 1 other saved receipt/, count: 1
    assert_select "#matched-receipts article", text: /Possible duplicate upload: 1 other saved receipt/, count: 1
    assert_select "a[href='#{receipts_path(duplicate_of: original.id)}']", text: "Review matching receipts"

    get receipts_path(duplicate_of: original.id)

    assert_select "#unmatched-receipts article", count: 1
    assert_select "#matched-receipts article", count: 1
    assert_select "article", text: /Private upload/, count: 0
    assert_select "a[href='#{receipts_path}']", text: "Show all receipts"

    patch receipt_path(original), params: { receipt: { notes: "Checked" }, duplicate_of: original.id }
    assert_redirected_to receipts_path(duplicate_of: original.id)
    assert_equal "Checked", original.reload.notes
    assert original.file.attached?
    assert repeat.reload.file.attached?

    get receipts_path(duplicate_of: foreign.id)
    assert_select "article", count: 0
  end

  test "classifies an unmatched receipt and carries its category to a later transaction" do
    category = @user.family.categories.create!(name: "Workshop supplies")
    replacement = @user.family.categories.create!(name: "Equipment")
    post receipts_path, params: { receipt: {
      name: "Workshop receipt", category_id: category.id,
      file: fixture_file_upload("profile_image.png", "image/png")
    } }
    receipt = @user.family.receipts.find_by!(name: "Workshop receipt")

    assert_redirected_to receipts_path(receipt_id: receipt.id, anchor: "receipt-#{receipt.id}")
    assert_equal category, receipt.category
    get receipts_path
    assert_select "#unmatched-receipts article", text: /Expense category: Workshop supplies/
    assert_select "select[id='receipt_#{receipt.id}_category_id'] option[value='#{category.id}'][selected]"

    transaction = transactions(:one)
    patch receipt_path(receipt), params: { transaction_id: transaction.id }
    assert_equal transaction, receipt.reload.matched_transaction
    assert_equal category, transaction.reload.category
    assert transaction.locked?(:category_id)

    patch receipt_path(receipt), params: { receipt: { category_id: replacement.id } }
    assert_equal replacement, receipt.reload.category
    assert_equal replacement, transaction.reload.category
  end

  test "keeps a manually classified transaction unmatched when categories conflict" do
    receipt_category = @user.family.categories.create!(name: "Workshop supplies")
    receipt = @user.family.receipts.create!(user: @user, name: "Workshop receipt", category: receipt_category,
      file: fixture_file_upload("profile_image.png", "image/png"))
    transaction = transactions(:one)
    transaction.lock_attr!(:category_id)

    patch receipt_path(receipt), params: { transaction_id: transaction.id }

    assert_redirected_to receipts_path
    assert_nil receipt.reload.transaction_id
    assert_equal categories(:food_and_drink), transaction.reload.category
  end

  test "searches only owned receipt names, notes, suggestions, and purchase dates" do
    first = @user.family.receipts.create!(
      user: @user, name: "Fuel", notes: "Workshop travel", purchased_on: Date.new(2026, 7, 5),
      file: fixture_file_upload("profile_image.png", "image/png")
    )
    second = @user.family.receipts.create!(
      user: @user, name: "image.png", suggested_name: "Workshop hardware",
      suggested_purchased_on: Date.new(2026, 7, 5),
      file: fixture_file_upload("profile_image.png", "image/png")
    )
    other_user = users(:empty)
    other_user.family.receipts.create!(
      user: other_user, name: "Workshop private",
      file: fixture_file_upload("profile_image.png", "image/png")
    )

    get receipts_path(receipt_query: "Workshop")
    assert_response :success
    assert_select "#unmatched-receipts h2", text: /\(2\)/
    assert_select "#unmatched-receipts article", count: 2
    assert_select "article", text: /Workshop private/, count: 0

    get receipts_path(receipt_query: "2026-07-05")
    assert_select "#unmatched-receipts article", count: 2
    assert_includes response.body, first.name
    assert_includes response.body, second.name
  end

  test "filters receipt evidence by activity entity and review tag" do
    personal = @user.family.financial_entities.create!(name: "Alex", kind: "personal")
    business = @user.family.financial_entities.create!(name: "Workshop", kind: "business")
    transaction = transactions(:one)
    transaction.entry.account.update!(financial_entity: personal)
    review_tag = @user.family.tags.create!(name: "Tax: Review")
    done_tag = @user.family.tags.create!(name: "Tax: Reviewed")
    unmatched = @user.family.receipts.create!(
      user: @user, name: "Business invoice", financial_entity: business, tags: [ review_tag ],
      file: fixture_file_upload("profile_image.png", "image/png")
    )
    matched = @user.family.receipts.create!(
      user: @user, name: "Personal payment", matched_transaction: transaction, tags: [ review_tag ],
      file: fixture_file_upload("profile_image.png", "image/png")
    )
    @user.family.receipts.create!(
      user: @user, name: "Reviewed business expense", financial_entity: business, tags: [ done_tag ],
      file: fixture_file_upload("profile_image.png", "image/png")
    )

    get receipts_path(entity_id: business.id, tag_id: review_tag.id)
    assert_response :success
    assert_select "#unmatched-receipts article", count: 1
    assert_select "#matched-receipts article", count: 0
    assert_includes response.body, unmatched.name
    assert_select "select[name='entity_id'] option[selected][value='#{business.id}']"
    assert_select "select[name='tag_id'] option[selected][value='#{review_tag.id}']"

    get receipts_path(entity_id: personal.id, tag_id: review_tag.id)
    assert_select "#unmatched-receipts article", count: 0
    assert_select "#matched-receipts article", count: 1
    assert_includes response.body, matched.name

    transaction.update!(financial_entity: business)
    get receipts_path(entity_id: business.id, tag_id: review_tag.id)
    assert_select "#unmatched-receipts article", count: 1
    assert_select "#matched-receipts article", count: 1

    other_family = users(:empty).family
    other_entity = other_family.financial_entities.create!(name: "Private", kind: "personal")
    other_tag = other_family.tags.create!(name: "Private")
    get receipts_path(entity_id: other_entity.id)
    assert_select "article", count: 0
    get receipts_path(tag_id: other_tag.id)
    assert_select "article", count: 0
  end

  test "moves a receipt between tax review tags without changing its other tags" do
    review = @user.family.tags.create!(name: "Tax: Review")
    reviewed = @user.family.tags.create!(name: "Tax: Reviewed")
    property = @user.family.tags.create!(name: "Household")
    receipt = @user.family.receipts.create!(user: @user, name: "House invoice", tags: [ review, property ],
      file: fixture_file_upload("profile_image.png", "image/png"))

    get receipts_path(tag_id: review.id)
    assert_select "#receipt-#{receipt.id} form[action='#{tax_review_receipt_path(receipt)}']",
      text: /Mark receipt reviewed/

    post tax_review_receipt_path(receipt), params: { state: "reviewed", tag_id: review.id }
    assert_redirected_to receipts_path(tag_id: review.id)
    assert_equal [ "Household", "Tax: Reviewed" ], receipt.reload.tags.pluck(:name).sort

    get receipts_path(tag_id: review.id)
    assert_select "#receipt-#{receipt.id}", count: 0
    get receipts_path(tag_id: reviewed.id)
    assert_select "#receipt-#{receipt.id} form[action='#{tax_review_receipt_path(receipt)}']",
      text: /Review receipt again/

    post tax_review_receipt_path(receipt), params: { state: "review" }
    assert_equal [ "Household", "Tax: Review" ], receipt.reload.tags.pluck(:name).sort

    post tax_review_receipt_path(receipt), params: { state: "review" }
    assert_equal [ "Household", "Tax: Review" ], receipt.reload.tags.pluck(:name).sort

    post tax_review_receipt_path(receipt), params: { state: "other" }
    assert_response :unprocessable_entity
    assert_equal [ "Household", "Tax: Review" ], receipt.reload.tags.pluck(:name).sort
  end

  test "keeps receipt filters when searching transactions and saving details" do
    entity = @user.family.financial_entities.create!(name: "Workshop", kind: "business")
    review_tag = @user.family.tags.create!(name: "Tax: Review")
    receipt = @user.family.receipts.create!(
      user: @user, name: "Business invoice", financial_entity: entity, tags: [ review_tag ],
      file: fixture_file_upload("profile_image.png", "image/png")
    )

    get receipts_path(entity_id: entity.id, tag_id: review_tag.id, transaction_query: "camera")
    assert_response :success
    assert_select "form[action='#{receipts_path}'] input[type=hidden][name='entity_id'][value='#{entity.id}']"
    assert_select "form[action='#{receipts_path}'] input[type=hidden][name='tag_id'][value='#{review_tag.id}']"

    patch receipt_path(receipt), params: {
      receipt: { notes: "Check GST" }, entity_id: entity.id, tag_id: review_tag.id,
      transaction_query: "camera"
    }
    assert_redirected_to receipts_path(entity_id: entity.id, tag_id: review_tag.id, transaction_query: "camera")
    assert_equal "Check GST", receipt.reload.notes
  end

  test "filters receipts by July to June financial year using known dates then local upload date" do
    @user.family.update!(timezone: "Australia/Melbourne")
    create_receipt = ->(name, **attributes) {
      @user.family.receipts.create!(
        { user: @user, name:, file: fixture_file_upload("profile_image.png", "image/png") }.merge(attributes)
      )
    }
    create_receipt.call("June purchase", purchased_on: Date.new(2026, 6, 30))
    july = create_receipt.call("July purchase", purchased_on: Date.new(2026, 7, 1),
      matched_transaction: transactions(:one))
    create_receipt.call("Suggested July date", suggested_purchased_on: Date.new(2026, 7, 1))
    create_receipt.call("Uploaded July local", created_at: Time.utc(2026, 6, 30, 15, 30))
    create_receipt.call("Uploaded June local", created_at: Time.utc(2026, 6, 30, 13, 30))
    create_receipt.call("Confirmed June over suggestion", purchased_on: Date.new(2026, 6, 30),
      suggested_purchased_on: Date.new(2026, 7, 1))

    get receipts_path(financial_year: 2026)
    assert_response :success
    assert_select "#unmatched-receipts article", count: 2
    assert_select "#matched-receipts article", count: 1
    assert_includes response.body, july.name
    assert_select "select[name='financial_year'] option[selected][value='2026']"

    get receipts_path(financial_year: 2025)
    assert_response :success
    assert_select "#unmatched-receipts article", count: 3
    assert_select "#matched-receipts article", count: 0

    get receipts_path(financial_year: "invalid")
    assert_response :bad_request
  end

  test "keeps financial year selection after editing a receipt" do
    receipt = @user.family.receipts.create!(
      user: @user, name: "July supplies", purchased_on: Date.new(2026, 7, 3),
      file: fixture_file_upload("profile_image.png", "image/png")
    )

    patch receipt_path(receipt), params: { receipt: { notes: "Check allocation" }, financial_year: 2026 }

    assert_redirected_to receipts_path(financial_year: 2026)
    assert_equal "Check allocation", receipt.reload.notes
  end

  test "pages the unmatched inbox while keeping matched evidence visible" do
    21.times do |index|
      @user.family.receipts.create!(
        user: @user, name: "Page receipt #{index + 1}", created_at: Time.current + index.seconds,
        file: fixture_file_upload("profile_image.png", "image/png")
      )
    end
    @user.family.receipts.create!(
      user: @user, name: "Matched evidence", matched_transaction: transactions(:one),
      file: fixture_file_upload("profile_image.png", "image/png")
    )

    get receipts_path
    assert_response :success
    assert_select "#unmatched-receipts h2", text: /\(21\)/
    assert_select "#unmatched-receipts article", count: 20
    assert_select "#matched-receipts article", count: 1
    assert_select "select[id^='receipt_transaction_']", count: 0

    get receipts_path(unmatched_page: 2)
    assert_response :success
    assert_select "#unmatched-receipts article", count: 1
    assert_select "#matched-receipts article", count: 1
    assert_includes response.body, "Page receipt 1"
  end

  test "keeps inbox search and page after editing a receipt" do
    receipt = @user.family.receipts.create!(
      user: @user, name: "Page receipt",
      file: fixture_file_upload("profile_image.png", "image/png")
    )

    patch receipt_path(receipt), params: {
      receipt: { name: "Page receipt updated" }, receipt_query: "Page", unmatched_page: 2
    }

    assert_redirected_to receipts_path(receipt_query: "Page", unmatched_page: 2)
    assert_equal "Page receipt updated", receipt.reload.name
  end

  test "captures a receipt without a bank transaction and matches it later" do
    assert_difference("Receipt.count", 1) do
      post receipts_path, params: {
        receipt: {
          name: "Office supplies",
          purchased_on: Date.current,
          recorded_amount: "42.35",
          amount_currency: "AUD",
          gst_shown_amount_aud: "3.85",
          deductible_use_percentage: "75",
          file: fixture_file_upload("profile_image.png", "image/png")
        }
      }
    end

    receipt = Receipt.order(:created_at).last
    assert_redirected_to receipts_path(receipt_id: receipt.id, anchor: "receipt-#{receipt.id}")
    assert receipt.file.attached?
    assert_equal @user, receipt.user
    assert_nil receipt.transaction_id
    assert_equal BigDecimal("42.35"), receipt.recorded_amount
    assert_equal "AUD", receipt.amount_currency
    assert_equal BigDecimal("3.85"), receipt.gst_shown_amount_aud
    assert_equal BigDecimal("75"), receipt.deductible_use_percentage

    get receipts_path
    assert_select "a[href=?]", new_transaction_path(receipt_id: receipt.id), text: /Create manual expense/

    patch receipt_path(receipt), params: { transaction_id: transactions(:one).id }
    assert_redirected_to receipts_path
    assert_equal transactions(:one), receipt.reload.matched_transaction
    assert receipt.file.attached?

    get receipts_path
    assert_select "h2", text: /Unmatched receipts \(0\)/
    assert_select "h2", text: /Matched receipts \(1\)/

    patch receipt_path(receipt), params: { transaction_id: "" }
    assert_nil receipt.reload.transaction_id
    assert receipt.file.attached?
  end

  test "captures confirmed details and automatically matches one clear transaction" do
    entry = entries(:transaction)
    entry.update!(name: "BUNNINGS WAREHOUSE", date: Date.new(2026, 7, 14),
      amount: 27.45, currency: "AUD")

    post receipts_path, params: {
      receipt: {
        name: "Bunnings Warehouse", purchased_on: "2026-07-12", recorded_amount: "27.45",
        amount_currency: "AUD", file: fixture_file_upload("profile_image.png", "image/png")
      }
    }

    receipt = @user.family.receipts.order(:created_at).last
    assert_redirected_to receipts_path(receipt_id: receipt.id, anchor: "receipt-#{receipt.id}")
    assert_match(/matched automatically/, flash[:notice])
    assert_equal entry.transaction, receipt.matched_transaction
    assert receipt.file.attached?
  end

  test "accepting OCR details automatically matches one clear transaction" do
    entry = entries(:transaction)
    entry.update!(name: "BUNNINGS WAREHOUSE", date: Date.new(2026, 7, 14),
      amount: 27.45, currency: "AUD")
    receipt = @user.family.receipts.create!(user: @user, name: "profile_image.png", extraction_status: "complete",
      suggested_name: "Bunnings Warehouse", suggested_purchased_on: Date.new(2026, 7, 12),
      suggested_amount: 27.45, suggested_supplier_abn: "51824753556",
      file: fixture_file_upload("profile_image.png", "image/png"))

    assert_nil receipt.transaction_id
    patch receipt_path(receipt), params: { receipt: { accept_suggestions: "1" } }

    assert_redirected_to receipts_path
    assert_match(/matched automatically/, flash[:notice])
    assert_equal entry.transaction, receipt.reload.matched_transaction
    assert_equal BigDecimal("27.45"), receipt.recorded_amount
    assert_equal "51824753556", receipt.supplier_abn
  end

  test "saves a corrected supplier ABN without changing the receipt file" do
    receipt = @user.family.receipts.create!(user: @user, name: "Tax invoice",
      file: fixture_file_upload("profile_image.png", "image/png"))
    original = receipt.file.download

    patch receipt_path(receipt), params: { receipt: { supplier_abn: "51 824 753 556" } }

    assert_response :see_other
    assert_equal "51824753556", receipt.reload.supplier_abn
    assert_equal original, receipt.file.download
    get receipts_path(receipt_id: receipt.id)
    assert_select "#receipt-#{receipt.id}", text: /Supplier ABN: 51824753556/
  end

  test "editing receipt details can automatically match without matching on later note edits" do
    entry = entries(:transaction)
    entry.update!(name: "BUNNINGS WAREHOUSE", date: Date.new(2026, 7, 14),
      amount: 27.45, currency: "AUD")
    receipt = @user.family.receipts.create!(user: @user, name: "profile_image.png",
      file: fixture_file_upload("profile_image.png", "image/png"))

    patch receipt_path(receipt), params: { receipt: { notes: "Review later" } }
    assert_nil receipt.reload.transaction_id

    patch receipt_path(receipt), params: {
      receipt: { name: "Bunnings Warehouse", purchased_on: "2026-07-12",
        recorded_amount: "27.45", amount_currency: "AUD" }
    }

    assert_redirected_to receipts_path
    assert_match(/matched automatically/, flash[:notice])
    assert_equal entry.transaction, receipt.reload.matched_transaction
    assert_equal "Review later", receipt.notes
  end

  test "captures family tags and carries them onto a matched expense" do
    other_tag = users(:empty).family.tags.create!(name: "Other family")
    transaction = transactions(:one)
    transaction.tags = [ tags(:two) ]

    post receipts_path, params: {
      receipt: {
        name: "Tax review evidence", tag_ids: [ tags(:one).id, other_tag.id ],
        file: fixture_file_upload("profile_image.png", "image/png")
      }
    }
    receipt = Receipt.order(:created_at).last
    assert_equal [ tags(:one).id ], receipt.tag_ids
    original_bytes = receipt.file.download

    patch receipt_path(receipt), params: { transaction_id: transaction.id }

    assert_redirected_to receipts_path
    assert_equal [ tags(:one).id, tags(:two).id ].sort, transaction.reload.tag_ids.sort
    assert_equal transaction, receipt.reload.matched_transaction
    assert_equal original_bytes, receipt.file.download

    get receipts_path
    assert_select "p", text: /Expense tags:.*Trips/
  end

  test "invalid unmatched receipt details do not change its tags" do
    receipt = @user.family.receipts.create!(
      user: @user, name: "Tax review evidence", tags: [ tags(:one) ],
      file: fixture_file_upload("profile_image.png", "image/png")
    )

    patch receipt_path(receipt), params: {
      receipt: { recorded_amount: "-1", tag_ids: [ tags(:two).id ] }
    }

    assert_redirected_to receipts_path
    assert_equal [ tags(:one).id ], receipt.reload.tag_ids
    assert_nil receipt.recorded_amount
  end

  test "edits review-only tax evidence after matching without changing the expense amount" do
    transaction = transactions(:one)
    receipt = @user.family.receipts.create!(
      user: @user, name: "Office supplies", matched_transaction: transaction,
      recorded_amount: 110, amount_currency: "AUD",
      file: fixture_file_upload("profile_image.png", "image/png")
    )
    original_file = receipt.file.download
    original_amount = transaction.entry.amount

    patch receipt_path(receipt), params: {
      receipt: { gst_shown_amount_aud: "10.00", deductible_use_percentage: "80" }
    }

    assert_redirected_to receipts_path
    assert_equal BigDecimal("10"), receipt.reload.gst_shown_amount_aud
    assert_equal BigDecimal("80"), receipt.deductible_use_percentage
    assert_equal original_file, receipt.file.download
    assert_equal original_amount, transaction.entry.reload.amount

    patch receipt_path(receipt), params: {
      receipt: { gst_shown_amount_aud: "120", deductible_use_percentage: "105" }
    }
    assert_redirected_to receipts_path
    assert_equal BigDecimal("10"), receipt.reload.gst_shown_amount_aud
    assert_equal BigDecimal("80"), receipt.deductible_use_percentage
    assert_equal original_file, receipt.file.download
  end

  test "shows a possible transaction match but waits for confirmation" do
    entry = entries(:transaction)
    entry.update!(date: Date.current, amount: 13.20, currency: "AUD")
    receipt = @user.family.receipts.create!(
      user: @user, name: "Shop", suggested_purchased_on: Date.current,
      suggested_amount: 13.20, extraction_status: "complete",
      file: fixture_file_upload("profile_image.png", "image/png")
    )

    get receipts_path

    assert_response :success
    assert_select "form[action='#{receipt_path(receipt)}'] input[name='transaction_id'][value='#{entry.entryable_id}']"
    assert_nil receipt.reload.transaction_id

    receipt.update!(purchased_on: Date.current, suggested_purchased_on: Date.current - 30.days)
    get receipts_path
    assert_select "form[action='#{receipt_path(receipt)}'] input[name='transaction_id'][value='#{entry.entryable_id}']"

    receipt.update!(recorded_amount: 13.20, suggested_amount: 99.99)
    get receipts_path
    assert_select "form[action='#{receipt_path(receipt)}'] input[name='transaction_id'][value='#{entry.entryable_id}']"
  end

  test "keeps OCR suggestions unconfirmed until explicitly accepted" do
    receipt = @user.family.receipts.create!(
      user: @user, name: "profile_image.png", extraction_status: "complete",
      suggested_name: "BUNNINGS WAREHOUSE",
      suggested_purchased_on: Date.new(2026, 7, 5), suggested_amount: 27.45,
      suggested_gst_amount_aud: 2.50,
      file: fixture_file_upload("profile_image.png", "image/png")
    )
    original_bytes = receipt.file.download

    get receipts_path
    assert_response :success
    assert_select "#unmatched-receipts article", text: /Suggested purchase date: 2026-07-05/
    assert_select "#unmatched-receipts article", text: /Suggested receipt total: 27.45/
    assert_select "#unmatched-receipts article", text: /Suggested GST printed: AUD 2.50/

    patch receipt_path(receipt), params: { receipt: { financial_entity_id: "" } }
    assert_nil receipt.reload.recorded_amount
    assert_nil receipt.gst_shown_amount_aud
    assert_nil receipt.purchased_on
    assert_equal "profile_image.png", receipt.name

    patch receipt_path(receipt), params: { receipt: { accept_suggestions: "1" } }
    assert_redirected_to receipts_path
    assert_equal BigDecimal("27.45"), receipt.reload.recorded_amount
    assert_equal Date.new(2026, 7, 5), receipt.purchased_on
    assert_equal "BUNNINGS WAREHOUSE", receipt.name
    assert_equal "AUD", receipt.amount_currency
    assert_equal BigDecimal("2.50"), receipt.gst_shown_amount_aud
    assert_equal original_bytes, receipt.file.download

    get receipts_path
    assert_response :success
    assert_select "#unmatched-receipts article", text: /Suggested name:/, count: 0
    assert_select "#unmatched-receipts article", text: /Suggested purchase date:/, count: 0
    assert_select "#unmatched-receipts article", text: /Suggested receipt total:/, count: 0
    assert_select "#unmatched-receipts article", text: /Suggested GST:/, count: 0
    assert_select "#unmatched-receipts article form button", text: /Confirm suggested details/, count: 0
  end

  test "polls an owned receipt while extraction is pending and stops when suggestions arrive" do
    receipt = @user.family.receipts.create!(
      user: @user, name: "profile_image.png", extraction_status: "pending",
      file: fixture_file_upload("profile_image.png", "image/png")
    )
    frame = "turbo-frame#receipt_extraction_#{receipt.id}"
    status_path = extraction_status_receipt_path(receipt, receipt_query: "profile_image")

    get receipts_path(receipt_query: "profile_image")
    assert_response :success
    assert_select "#{frame}[data-controller='polling'][data-polling-url-value='#{status_path}']", text: /Reading receipt/

    get status_path
    assert_response :success
    assert_select "#{frame}[data-controller='polling'][data-polling-url-value='#{status_path}']", text: /Reading receipt/

    receipt.update!(extraction_status: "complete", suggested_name: "BUNNINGS WAREHOUSE", suggested_amount: 27.45)
    get status_path
    assert_response :success
    assert_select "#{frame}[data-polling-url-value]", count: 0
    assert_select frame, text: /Suggested receipt total: 27.45/
    assert_select "#{frame} form[data-turbo-frame='_top'] input[name='receipt[accept_suggestions]'][value='1']"
    assert_nil receipt.reload.recorded_amount
    assert_equal "profile_image.png", receipt.name

    receipt.update!(extraction_status: "failed")
    get status_path
    assert_select "#{frame}[data-polling-url-value]", count: 0
    assert_select frame, text: /Text could not be read/
  end

  test "does not expose another family's extraction status" do
    other_user = users(:empty)
    receipt = other_user.family.receipts.create!(
      user: other_user, name: "Private receipt", extraction_status: "complete",
      suggested_name: "PRIVATE SUPPLIER",
      file: fixture_file_upload("profile_image.png", "image/png")
    )

    get extraction_status_receipt_path(receipt)

    assert_response :not_found
    assert_not_includes response.body, "PRIVATE SUPPLIER"
  end

  test "accepting OCR details does not replace a custom receipt name" do
    receipt = @user.family.receipts.create!(
      user: @user, name: "My notes", extraction_status: "complete",
      suggested_name: "BUNNINGS WAREHOUSE", suggested_amount: 27.45,
      gst_shown_amount_aud: 1.50, suggested_gst_amount_aud: 2.50,
      file: fixture_file_upload("profile_image.png", "image/png")
    )

    patch receipt_path(receipt), params: { receipt: { accept_suggestions: "1" } }

    assert_equal "My notes", receipt.reload.name
    assert_equal BigDecimal("27.45"), receipt.recorded_amount
    assert_equal BigDecimal("1.50"), receipt.gst_shown_amount_aud
  end

  test "offers confirmation when local extraction finds only a name" do
    receipt = @user.family.receipts.create!(
      user: @user, name: "profile_image.png", extraction_status: "complete",
      suggested_name: "BUNNINGS WAREHOUSE",
      file: fixture_file_upload("profile_image.png", "image/png")
    )

    get receipts_path

    assert_response :success
    assert_select "form[action='#{receipt_path(receipt)}'] button", text: /Confirm suggested details/
  end

  test "queues reading for an existing receipt without changing its evidence" do
    receipt = @user.family.receipts.create!(
      user: @user, name: "Older receipt",
      file: fixture_file_upload("profile_image.png", "image/png")
    )
    original = receipt.file.download

    assert_enqueued_with(job: ExtractReceiptDetailsJob, args: [ receipt ]) do
      post extract_receipt_path(receipt)
    end

    assert_redirected_to receipts_path
    assert_equal "pending", receipt.reload.extraction_status
    assert_equal original, receipt.file.download
  end

  test "finds older transactions by description, account, or purchase date" do
    entry = entries(:transaction)
    entry.update!(name: "Historical camera supplies", date: Date.new(2023, 7, 12))
    receipt = @user.family.receipts.create!(
      user: @user,
      name: "Old receipt",
      file: fixture_file_upload("profile_image.png", "image/png")
    )
    option = "select[id='receipt_transaction_#{receipt.id}'] option[value='#{entry.entryable_id}']"

    get receipts_path(transaction_query: "Historical camera")
    assert_response :success
    assert_select option, text: /Historical camera supplies/

    get receipts_path(transaction_query: entry.account.name)
    assert_select option

    get receipts_path(transaction_query: "2023-07-12")
    assert_select option

    get receipts_path(transaction_query: "Unrelated search")
    assert_select option, count: 0

    patch receipt_path(receipt), params: { transaction_id: entry.entryable_id, transaction_query: "Historical camera" }
    assert_redirected_to receipts_path(transaction_query: "Historical camera")
    assert_equal entry.transaction, receipt.reload.matched_transaction
  end

  test "does not permit matching another family's transaction" do
    other_user = users(:empty)
    receipt = other_user.family.receipts.create!(
      user: other_user,
      name: "Private receipt",
      file: fixture_file_upload("profile_image.png", "image/png")
    )
    sign_in other_user

    patch receipt_path(receipt), params: { transaction_id: transactions(:one).id }
    assert_response :not_found
    assert_nil receipt.reload.transaction_id
  end

  test "matching an allocated receipt carries its entity onto a personal payment account expense" do
    account = accounts(:depository)
    transaction = transactions(:one)
    personal = @user.family.financial_entities.create!(name: "Alex", kind: "personal")
    business = @user.family.financial_entities.create!(name: "Workshop", kind: "business")
    account.update!(owner_financial_entity: personal, financial_entity: personal)
    receipt = @user.family.receipts.create!(
      user: @user, name: "Business supplies", financial_entity: business,
      file: fixture_file_upload("profile_image.png", "image/png")
    )
    original_bytes = receipt.file.download

    patch receipt_path(receipt), params: { transaction_id: transaction.id }

    assert_redirected_to receipts_path
    assert_equal transaction, receipt.reload.matched_transaction
    assert_equal business, transaction.reload.financial_entity
    assert transaction.locked?(:financial_entity_id)
    assert_equal personal, account.reload.owner_financial_entity
    assert_equal personal, account.financial_entity
    assert_equal original_bytes, receipt.file.download
  end

  test "matching refuses conflicting expense entities without moving the receipt" do
    transaction = transactions(:one)
    personal = @user.family.financial_entities.create!(name: "Alex", kind: "personal")
    business = @user.family.financial_entities.create!(name: "Workshop", kind: "business")
    transaction.update!(financial_entity: personal)
    receipt = @user.family.receipts.create!(
      user: @user, name: "Business supplies", financial_entity: business,
      file: fixture_file_upload("profile_image.png", "image/png")
    )

    patch receipt_path(receipt), params: { transaction_id: transaction.id }

    assert_redirected_to receipts_path
    assert_nil receipt.reload.matched_transaction
    assert_equal personal, transaction.reload.financial_entity
    assert_equal business, receipt.financial_entity
  end

  test "receipt inbox shows the linked transaction allocation after a transaction page edit" do
    transaction = transactions(:one)
    personal = @user.family.financial_entities.create!(name: "Alex", kind: "personal")
    business = @user.family.financial_entities.create!(name: "Workshop", kind: "business")
    receipt = @user.family.receipts.create!(
      user: @user, name: "Linked evidence", financial_entity: personal,
      matched_transaction: transaction, file: fixture_file_upload("profile_image.png", "image/png")
    )

    patch transaction_financial_entity_path(transaction), params: { financial_entity_id: business.id }
    get receipts_path

    assert_response :success
    assert_select "article", text: /Linked evidence.*Workshop/m
    assert_select "form[action='#{receipt_path(receipt)}'] select[name='receipt[financial_entity_id]'] option[value='#{business.id}'][selected]"

    patch receipt_path(receipt), params: { receipt: { financial_entity_id: personal.id } }
    assert_equal personal, transaction.reload.financial_entity
  end

  test "matched receipt uses the account default when the transaction has no override" do
    account = accounts(:depository)
    transaction = transactions(:one)
    personal = @user.family.financial_entities.create!(name: "Alex", kind: "personal")
    account.update!(financial_entity: personal)
    receipt = @user.family.receipts.create!(
      user: @user, name: "Linked evidence", matched_transaction: transaction,
      file: fixture_file_upload("profile_image.png", "image/png")
    )

    get receipts_path

    assert_response :success
    assert_select "article", text: /Linked evidence.*Alex/m
    assert_select "form[action='#{receipt_path(receipt)}'] select[name='receipt[financial_entity_id]'] option[value=''][selected]", text: /Use account default/
    assert_nil transaction.reload.financial_entity_id
  end

  test "a manual expense receipt cannot be directly rematched or unlinked" do
    transaction = transactions(:one)
    receipt = @user.family.receipts.create!(
      user: @user, name: "Manual expense evidence", matched_transaction: transaction,
      file: fixture_file_upload("profile_image.png", "image/png")
    )
    transaction.update!(extra: transaction.extra.merge("created_from_receipt_id" => receipt.id))

    patch receipt_path(receipt), params: { transaction_id: "" }

    assert_redirected_to receipts_path
    assert_equal transaction, receipt.reload.matched_transaction
  end

  test "changes a captured receipt's entity without changing its evidence" do
    receipt = @user.family.receipts.create!(
      user: @user,
      name: "Later allocation",
      file: fixture_file_upload("profile_image.png", "image/png")
    )
    first = @user.family.financial_entities.create!(name: "Business", kind: "business")
    second = @user.family.financial_entities.create!(name: "Personal", kind: "personal")
    original_bytes = receipt.file.download

    patch receipt_path(receipt), params: { receipt: { financial_entity_id: first.id } }
    assert_redirected_to receipts_path
    assert_equal first, receipt.reload.financial_entity

    patch receipt_path(receipt), params: { receipt: { financial_entity_id: second.id } }
    assert_equal second, receipt.reload.financial_entity
    patch receipt_path(receipt), params: { receipt: { recorded_amount: "18.75", amount_currency: "AUD", purchased_on: "2026-07-05", name: "Updated receipt" } }
    assert_equal BigDecimal("18.75"), receipt.reload.recorded_amount
    assert_equal Date.new(2026, 7, 5), receipt.purchased_on
    assert_equal "Updated receipt", receipt.name
    assert_equal original_bytes, receipt.file.download
    assert_nil receipt.transaction_id
  end

  test "changing a matched receipt's entity updates activity but not payment account ownership" do
    account = accounts(:depository)
    transaction = transactions(:one)
    personal = @user.family.financial_entities.create!(name: "Alex", kind: "personal")
    business = @user.family.financial_entities.create!(name: "Workshop", kind: "business")
    account.update!(owner_financial_entity: personal)
    transaction.update!(financial_entity: personal)
    receipt = @user.family.receipts.create!(
      user: @user, name: "Business supplies", financial_entity: personal,
      matched_transaction: transaction, file: fixture_file_upload("profile_image.png", "image/png")
    )
    original_bytes = receipt.file.download

    patch receipt_path(receipt), params: { receipt: { financial_entity_id: business.id, name: "Updated supplies" } }

    assert_redirected_to receipts_path
    assert_equal business, receipt.reload.financial_entity
    assert_equal business, transaction.reload.financial_entity
    assert transaction.locked?(:financial_entity_id)
    assert_equal personal, account.reload.owner_financial_entity
    assert_equal "Updated supplies", receipt.name
    assert_equal original_bytes, receipt.file.download
  end

  test "invalid matched receipt details leave the transaction entity unchanged" do
    transaction = transactions(:one)
    business = @user.family.financial_entities.create!(name: "Business", kind: "business")
    receipt = @user.family.receipts.create!(
      user: @user, name: "Original", matched_transaction: transaction,
      file: fixture_file_upload("profile_image.png", "image/png")
    )

    patch receipt_path(receipt), params: { receipt: { financial_entity_id: business.id, recorded_amount: "-1" } }

    assert_redirected_to receipts_path
    assert_nil receipt.reload.financial_entity_id
    assert_nil transaction.reload.financial_entity_id
    assert_equal "Original", receipt.name
  end

  test "a read only account share cannot reallocate its matched expense through a receipt" do
    member = users(:family_member)
    transaction = transactions(:transfer_in)
    business = @user.family.financial_entities.create!(name: "Business", kind: "business")
    receipt = @user.family.receipts.create!(
      user: member, name: "Credit card evidence", matched_transaction: transaction,
      file: fixture_file_upload("profile_image.png", "image/png")
    )
    sign_in member

    patch receipt_path(receipt), params: { receipt: { financial_entity_id: business.id, name: "Changed" } }

    assert_redirected_to receipts_path
    assert_nil receipt.reload.financial_entity_id
    assert_nil transaction.reload.financial_entity_id
    assert_equal "Credit card evidence", receipt.name

    patch receipt_path(receipt), params: { receipt: { category_id: categories(:food_and_drink).id } }
    assert_redirected_to receipts_path
    assert_nil receipt.reload.category_id
    assert_nil transaction.reload.category_id
  end

  test "rejects another family's entity when changing a receipt" do
    receipt = @user.family.receipts.create!(
      user: @user,
      name: "Private evidence",
      file: fixture_file_upload("profile_image.png", "image/png")
    )
    other_entity = users(:empty).family.financial_entities.create!(name: "Elsewhere", kind: "personal")

    patch receipt_path(receipt), params: { receipt: { financial_entity_id: other_entity.id } }

    assert_response :not_found
    assert_nil receipt.reload.financial_entity_id
  end

  test "rejects another family's category when changing a receipt" do
    receipt = @user.family.receipts.create!(user: @user, name: "Private evidence",
      file: fixture_file_upload("profile_image.png", "image/png"))
    foreign_category = users(:empty).family.categories.create!(name: "Private category")

    patch receipt_path(receipt), params: { receipt: { category_id: foreign_category.id } }

    assert_response :not_found
    assert_nil receipt.reload.category_id
  end

  test "preserves a removed member's receipt for family admin recovery" do
    member = @user.family.users.create!(
      email: "removed-receipt-member@example.com", password: "Password1!", role: :member
    )
    receipt = member.family.receipts.new(user: member, name: "Orphaned evidence")
    receipt.file.attach(io: StringIO.new("receipt image"), filename: "evidence.png", content_type: "image/png")
    receipt.save!

    member.purge

    assert_nil receipt.reload.user_id
    assert_equal "receipt image", receipt.file.download

    get receipts_path
    assert_response :success
    assert_includes response.body, "Orphaned evidence"

    sign_in users(:family_member)
    get receipts_path
    assert_response :success
    assert_not_includes response.body, "Orphaned evidence"
  end
end
