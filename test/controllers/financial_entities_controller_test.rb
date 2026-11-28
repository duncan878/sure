require "test_helper"

class FinancialEntitiesControllerTest < ActionDispatch::IntegrationTest
  setup do
    sign_in @user = users(:family_admin)
    @entity = @user.family.financial_entities.create!(name: "Business", kind: "business")
  end

  test "shows a financial year overview and entity-filtered transactions link" do
    accounts(:depository).update!(financial_entity: @entity)

    get financial_entity_path(@entity, financial_year: 2026)

    assert_response :success
    assert_select "h1", text: "Business"
    assert_select "a[href='#{transactions_path(q: { financial_entity_id: @entity.id, start_date: Date.new(2026, 7, 1), end_date: Date.new(2027, 6, 30) })}']"
    assert_select "p", text: /Cashflow from reportable transactions/
  end

  test "does not show another family's entity" do
    other = users(:empty).family.financial_entities.create!(name: "Other", kind: "personal")

    get financial_entity_path(other)

    assert_response :not_found
  end

  test "rejects invalid financial year" do
    get financial_entity_path(@entity, financial_year: "invalid")

    assert_response :bad_request
  end

  test "entity views are reachable from the family dashboard and reports" do
    get root_path
    assert_select "a[href='#{financial_entities_path}']"

    get reports_path
    assert_select "a[href='#{financial_entities_path}']"
  end
end
