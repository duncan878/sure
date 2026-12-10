require "application_system_test_case"

class TaxDocumentInboxTest < ApplicationSystemTestCase
  setup do
    sign_in @user = users(:family_admin)
  end

  test "uploads and finds a reviewed tax document on a phone-sized screen" do
    review = @user.family.tags.create!(name: "Tax: Review")
    page.current_window.resize_to(390, 844)

    visit tax_documents_path(financial_year: 2026)
    within "form[action='#{tax_documents_path}'][method='post']" do
      attach_file "Document or photo", Rails.root.join("test/fixtures/files/profile_image.png")
      fill_in "Name", with: "Annual income statement"
      find("[data-tag-select-target='button']").click
      find("[role='option'][data-tag-name='Tax: Review']").click
      find("[data-tag-select-target='button']").click
      click_button "Save document"
    end

    assert_text "Tax document saved"
    document = @user.family.tax_documents.find_by!(name: "Annual income statement")
    assert_equal [ review.id ], document.tag_ids
    assert_selector "#tax-document-#{document.id}", text: "Tax: Review"

    visit tax_documents_path(financial_year: 2026, tag_id: review.id)
    assert_selector "#tax-document-#{document.id}", text: "Annual income statement"
    assert_link "Download original", href: download_tax_document_path(document)
  end
end
