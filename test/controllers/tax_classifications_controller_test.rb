require "test_helper"

class TaxClassificationsControllerTest < ActionDispatch::IntegrationTest
  setup do
    sign_in @user = users(:family_admin)
  end

  test "classifies and later changes a transaction without changing its spending category" do
    transaction = transactions(:one)
    original_category = transaction.category

    patch transaction_tax_category_path(transaction), params: { tax_category_code: "business_repairs", deductible_use_percentage: "75.5" }
    assert_response :see_other
    assert_equal "business_repairs", transaction.reload.tax_category_code
    assert_equal BigDecimal("75.5"), transaction.deductible_use_percentage
    assert_equal original_category, transaction.category

    patch transaction_tax_category_path(transaction), params: { tax_category_code: "rental_repairs" }
    assert_equal "rental_repairs", transaction.reload.tax_category_code

    patch transaction_tax_category_path(transaction), params: { tax_category_code: "" }
    assert_nil transaction.reload.tax_category_code
    assert_equal BigDecimal("75.5"), transaction.deductible_use_percentage

    patch transaction_tax_category_path(transaction), params: { tax_category_code: "", deductible_use_percentage: "" }
    assert_nil transaction.reload.deductible_use_percentage
  end

  test "rejects unknown codes and transactions outside the user's family" do
    transaction = transactions(:one)

    patch transaction_tax_category_path(transaction), params: { tax_category_code: "not_a_tax_category" }
    assert_response :unprocessable_entity
    assert_nil transaction.reload.tax_category_code

    patch transaction_tax_category_path(transaction), params: { tax_category_code: "business_repairs", deductible_use_percentage: "101" }
    assert_response :unprocessable_entity
    assert_nil transaction.reload.deductible_use_percentage

    sign_in users(:empty)
    patch transaction_tax_category_path(transaction), params: { tax_category_code: "business_repairs" }
    assert_response :not_found
    assert_nil transaction.reload.tax_category_code
  end
end
