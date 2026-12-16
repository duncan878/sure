require "test_helper"

class PropertyAllocationsControllerTest < ActionDispatch::IntegrationTest
  setup do
    sign_in @user = users(:family_admin)
  end

  test "links a transaction to a property independently of its payment account" do
    transaction = transactions(:one)
    property = accounts(:property)
    assert_not_equal property, transaction.entry.account

    get transaction_path(transaction.entry)
    assert_response :success
    assert_select "form[action='#{transaction_property_account_path(transaction)}'] select[name='property_account_id']"

    patch transaction_property_account_path(transaction), params: { property_account_id: property.id }
    assert_response :see_other
    assert_equal property, transaction.reload.property_account
    assert_equal accounts(:property).family, transaction.entry.account.family

    patch transaction_property_account_path(transaction), params: { property_account_id: "" }
    assert_response :see_other
    assert_nil transaction.reload.property_account
  end

  test "cannot link another family's property or change an inaccessible transaction" do
    transaction = transactions(:one)
    foreign_user = users(:empty)
    foreign_property = foreign_user.family.accounts.create!(name: "Private property", accountable: Property.new,
      balance: 0, currency: "AUD")

    patch transaction_property_account_path(transaction), params: { property_account_id: foreign_property.id }
    assert_response :not_found
    assert_nil transaction.reload.property_account

    sign_in foreign_user
    patch transaction_property_account_path(transaction), params: { property_account_id: accounts(:property).id }
    assert_response :not_found
    assert_nil transaction.reload.property_account
  end
end
