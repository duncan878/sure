require "test_helper"

class FinancialEntityAssignmentsControllerTest < ActionDispatch::IntegrationTest
  setup do
    sign_in @user = users(:family_admin)
    @entity = @user.family.financial_entities.create!(name: "Business", kind: "business")
  end

  test "shows entity management and transaction assignment controls" do
    get financial_entities_path
    assert_response :success
    assert_select "form[action='#{financial_entities_path}']"
    assert_select "select[name=owner_financial_entity_id]"
    assert_select "select[name=financial_entity_id]"

    get transaction_path(entries(:transaction))
    assert_response :success
    assert_select "form[action='#{transaction_financial_entity_path(transactions(:one))}']"
  end

  test "account owner, activity default, and transaction override remain separate" do
    account = accounts(:depository)
    transaction = transactions(:one)
    owner_entity = @user.family.financial_entities.create!(name: "Duncan", kind: "personal")

    patch account_financial_entity_path(account), params: {
      financial_entity_id: @entity.id, owner_financial_entity_id: owner_entity.id
    }
    assert_equal @entity, account.reload.financial_entity
    assert_equal owner_entity, account.owner_financial_entity
    assert_equal @entity, transaction.reload.effective_financial_entity

    other_entity = @user.family.financial_entities.create!(name: "Personal", kind: "personal")
    patch transaction_financial_entity_path(transaction), params: { financial_entity_id: other_entity.id }
    assert_equal other_entity, transaction.reload.effective_financial_entity
    assert transaction.locked?(:financial_entity_id)
    assert_equal @entity, account.reload.financial_entity
    assert_equal owner_entity, account.reload.owner_financial_entity

    patch transaction_financial_entity_path(transaction), params: { financial_entity_id: "" }
    assert_nil transaction.reload.financial_entity_id
    assert transaction.locked?(:financial_entity_id)
    assert_equal @entity, transaction.effective_financial_entity
  end

  test "rejects an entity from another family" do
    other = users(:empty).family.financial_entities.create!(name: "Elsewhere", kind: "personal")

    patch account_financial_entity_path(accounts(:depository)), params: { financial_entity_id: other.id }
    assert_response :not_found
    assert_nil accounts(:depository).reload.financial_entity_id

    patch account_financial_entity_path(accounts(:depository)), params: {
      financial_entity_id: @entity.id, owner_financial_entity_id: other.id
    }
    assert_response :not_found
    assert_nil accounts(:depository).reload.owner_financial_entity_id
  end
end
