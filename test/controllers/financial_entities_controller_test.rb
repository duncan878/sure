require "test_helper"

class FinancialEntitiesControllerTest < ActionDispatch::IntegrationTest
  setup do
    sign_in @user = users(:family_admin)
    @entity = @user.family.financial_entities.create!(name: "Business", kind: "business")
  end

  test "shows a financial year overview and entity-filtered transactions link" do
    accounts(:depository).update!(financial_entity: @entity)
    receipt = @user.family.receipts.new(
      user: @user, financial_entity: @entity, name: "Business evidence", purchased_on: Date.new(2026, 7, 12)
    )
    receipt.file.attach(io: StringIO.new("receipt bytes"), filename: "receipt.png", content_type: "image/png")
    receipt.save!

    get financial_entity_path(@entity, financial_year: 2026)

    assert_response :success
    assert_select "h1", text: "Business"
    assert_select "a[href='#{transactions_path(q: { financial_entity_id: @entity.id, start_date: Date.new(2026, 7, 1), end_date: Date.new(2027, 6, 30) })}']"
    assert_select "p", text: /Cashflow from reportable transactions/
    assert_select "a[href='#{receipts_path(entity_id: @entity.id, financial_year: 2026)}']", text: /Unmatched receipts awaiting processing: 1/
    assert_select "p", text: /excluded from the cashflow totals/
  end

  test "does not show another family's entity" do
    other = users(:empty).family.financial_entities.create!(name: "Other", kind: "personal")

    get financial_entity_path(other)

    assert_response :not_found
  end

  test "rejects invalid financial year" do
    get financial_entity_path(@entity, financial_year: "invalid")

    assert_response :bad_request

    get root_path(financial_entity_id: @entity.id, financial_year: "invalid")
    assert_response :bad_request

    get reports_path(financial_entity_id: @entity.id, financial_year: "invalid")
    assert_response :bad_request
  end

  test "entity selection is available on the family dashboard and reports" do
    get root_path
    assert_select "select[name=financial_entity_id] option[value='#{@entity.id}']"

    get reports_path
    assert_select "select[name=financial_entity_id] option[value='#{@entity.id}']"
  end

  test "dashboard and reports show only the selected entity's financial year view" do
    accounts(:depository).update!(financial_entity: @entity)
    accounts(:depository).update!(owner_financial_entity: @entity)
    year = Date.current.month >= 7 ? Date.current.year : Date.current.year - 1

    get root_path(financial_entity_id: @entity.id, financial_year: year)
    assert_response :success
    assert_select "select[name=financial_entity_id] option[selected][value='#{@entity.id}']"
    assert_select "h1", text: "Business"
    assert_select "[data-section-key]", count: 0
    assert_select "h2", text: "Monthly cashflow"
    assert_select "h2", text: "Expenses by category"
    assert_select "td", text: "Food & Drink"
    assert_select "a[href='#{account_path(accounts(:depository))}']", text: "Checking Account"
    assert_select "a[href='#{root_path(financial_entity_id: @entity.id, financial_year: year - 1)}']"

    get reports_path(financial_entity_id: @entity.id, financial_year: year)
    assert_response :success
    assert_select "select[name=financial_entity_id] option[selected][value='#{@entity.id}']"
    assert_select "h1", text: "Business"
    assert_select "h2", text: "Monthly cashflow"
    assert_select "h2", text: "Expenses by category"
    assert_select "a[href='#{account_path(accounts(:depository))}']", text: "Checking Account"
    assert_select "a[href='#{transactions_path(q: { financial_entity_id: @entity.id, start_date: Date.new(year, 7, 1), end_date: Date.new(year + 1, 6, 30) })}']"
  end

  test "account ownership does not assign its transactions to the owner entity" do
    account = accounts(:depository)
    account.update!(owner_financial_entity: @entity)
    year = Date.current.month >= 7 ? Date.current.year : Date.current.year - 1

    get root_path(financial_entity_id: @entity.id, financial_year: year)

    assert_response :success
    assert_select "a[href='#{account_path(account)}']", text: "Checking Account"
    assert_select "p", text: "No activity in this financial year."
    assert_nil transactions(:one).effective_financial_entity
  end

  test "dashboard and reports reject an entity from another family" do
    other = users(:empty).family.financial_entities.create!(name: "Other", kind: "personal")

    get root_path(financial_entity_id: other.id)
    assert_response :not_found

    get reports_path(financial_entity_id: other.id)
    assert_response :not_found
  end
end
