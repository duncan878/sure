require "application_system_test_case"

class ReceiptInboxTest < ApplicationSystemTestCase
  setup do
    sign_in @user = users(:family_admin)
  end

  test "captures a receipt on a phone-sized screen and matches it later" do
    entry = entries(:transaction)
    entry.update!(name: "Historical camera supplies", date: Date.new(2023, 7, 12))
    entry.transaction.update!(category: nil)
    page.current_window.resize_to(390, 844)

    visit receipts_path
    assert_selector "input[name='receipt[file]'][capture='environment']"
    attach_file "Photo or PDF", Rails.root.join("test/fixtures/files/profile_image.png")
    find("summary", text: "Add details (optional)").click
    assert_includes page.evaluate_script("Array.from(document.querySelector('#new_receipt_category_id').options).map(option => option.text)"), "Test"
    page.execute_script("document.querySelector('#new_receipt_category_id').scrollIntoView({ block: 'center' })")
    find("#new_receipt_category_id").select("Test")
    click_button "Save receipt"

    assert_selector "h2", text: "Unmatched receipts (1)"
    receipt = Receipt.find_by!(name: "profile_image.png")
    assert receipt.file.attached?
    assert_nil receipt.transaction_id
    assert_equal categories(:one), receipt.category

    fill_in "Find a transaction to match", with: "Historical camera"
    within "#unmatched-receipts" do
      click_button "Search"
    end
    within "article", text: "profile_image.png" do
      option = find("select[name='transaction_id'] option", text: /Historical camera supplies/)
      option.select_option
      option.ancestor("form").find("button[type='submit']").click
    end

    assert_selector "h2", text: "Matched receipts (1)"
    assert_equal entry.transaction, receipt.reload.matched_transaction
    assert_equal categories(:one), entry.transaction.reload.category
    assert receipt.file.attached?
  end
end
