require "test_helper"

class ReceiptsControllerTest < ActionDispatch::IntegrationTest
  setup do
    sign_in @user = users(:family_admin)
  end

  test "shows the capture form and unmatched inbox" do
    get receipts_path

    assert_response :success
    assert_select "input[type=file][name='receipt[file]']"
    assert_select "h2", text: /Unmatched receipts/
  end

  test "captures a receipt without a bank transaction and matches it later" do
    assert_difference("Receipt.count", 1) do
      post receipts_path, params: {
        receipt: {
          name: "Office supplies",
          purchased_on: Date.current,
          file: fixture_file_upload("profile_image.png", "image/png")
        }
      }
    end

    receipt = Receipt.order(:created_at).last
    assert_redirected_to receipts_path
    assert receipt.file.attached?
    assert_nil receipt.transaction_id

    patch receipt_path(receipt), params: { transaction_id: transactions(:one).id }
    assert_redirected_to receipts_path
    assert_equal transactions(:one), receipt.reload.matched_transaction
    assert receipt.file.attached?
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
end
