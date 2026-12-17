require "application_system_test_case"

class TaxEvidenceReceiptReviewTest < ApplicationSystemTestCase
  setup do
    sign_in @user = users(:family_admin)
  end

  test "finds an unmatched receipt whose suggested date and amount need confirmation" do
    entity = @user.family.financial_entities.create!(name: "Sample workshop", kind: "business")
    receipt = File.open(Rails.root.join("test/fixtures/files/profile_image.png")) do |file|
      @user.family.receipts.create!(user: @user, name: "Sample hardware receipt",
        suggested_purchased_on: Date.new(2026, 8, 12), suggested_amount: 48.50,
        financial_entity: entity, tax_category_code: "business_other", file:)
    end

    page.current_window.resize_to(390, 844)
    visit tax_evidence_path(financial_year: 2026, financial_entity_id: entity.id)
    assert_link "Download accountant evidence",
      href: download_tax_evidence_path(financial_year: 2026, financial_entity_id: entity.id)
    within "#unmatched-receipts" do
      click_link "Needs details (1)"
      assert_text "Sample hardware receipt"
      assert_text "OCR suggestion"
      assert_text "Purchase date and Receipt amount"
      page.execute_script("document.querySelector('#unmatched-receipts').scrollIntoView({ block: 'start' })")
      screenshot = Rails.root.join("tmp/screenshots/tax-evidence-receipt-review.png")
      FileUtils.mkdir_p(screenshot.dirname)
      page.save_screenshot(screenshot)
      click_link receipt.name
    end

    assert_current_path receipts_path(receipt_id: receipt.id)
    assert_selector "article#receipt-#{receipt.id}"
    assert_selector "article#receipt-#{receipt.id} details[open] summary", text: "Edit receipt details"
  end
end
