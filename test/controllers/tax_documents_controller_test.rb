require "test_helper"

class TaxDocumentsControllerTest < ActionDispatch::IntegrationTest
  setup do
    sign_in @user = users(:family_admin)
    @entity = @user.family.financial_entities.create!(name: "Tax owner", kind: "personal")
  end

  test "uploads a document without a bank transaction and lets its uploader download it" do
    post tax_documents_path, params: { tax_document: {
      financial_year: 2026, financial_entity_id: @entity.id, tax_category_code: "employment_income",
      file: fixture_file_upload("profile_image.png", "image/png")
    } }

    document = @user.family.tax_documents.find_by!(name: "profile_image.png")
    assert_redirected_to tax_documents_path(financial_year: 2026, anchor: "tax-document-#{document.id}")
    assert_equal @user, document.user
    assert_equal @entity, document.financial_entity
    assert_equal "employment_income", document.tax_category_code

    get tax_documents_path(financial_year: 2026, financial_entity_id: @entity.id)
    assert_response :success
    assert_select "a[href='#{download_tax_document_path(document)}']", text: "Download original"

    get download_tax_document_path(document)
    assert_response :success
    assert_equal "image/png", response.media_type
    assert_equal document.file.download, response.body
  end

  test "updates classification without changing the original file" do
    document = create_document(@user)
    original_bytes = document.file.download

    patch tax_document_path(document), params: { tax_document: {
      name: "Reclassified", financial_year: 2027, financial_entity_id: @entity.id,
      tax_category_code: "trust_distribution", notes: "Confirm with accountant"
    } }

    assert_redirected_to tax_documents_path(financial_year: 2027, anchor: "tax-document-#{document.id}")
    assert_equal "Reclassified", document.reload.name
    assert_equal @entity, document.financial_entity
    assert_equal "trust_distribution", document.tax_category_code
    assert_equal original_bytes, document.file.download
  end

  test "filters documents by financial year, entity and category" do
    included = create_document(@user)
    included.update!(financial_entity: @entity, tax_category_code: "employment_income")
    create_document(@user).update!(financial_year: 2025)

    get tax_documents_path(financial_year: 2026, financial_entity_id: @entity.id,
      tax_category_code: "employment_income")
    assert_response :success
    assert_select "#tax-document-#{included.id}", count: 1
    assert_select "article[id^='tax-document-']", count: 1

    get tax_documents_path(financial_year: 2026, tax_category_code: "unclassified")
    assert_select "#tax-document-#{included.id}", count: 0

    get tax_documents_path(tax_category_code: "invalid")
    assert_response :bad_request
  end

  test "saves review tags and filters the inbox without exposing another user's document" do
    review = @user.family.tags.create!(name: "Tax: Review")
    post tax_documents_path, params: { tax_document: {
      financial_year: 2026, financial_entity_id: @entity.id,
      tag_ids: [ review.id ], file: fixture_file_upload("profile_image.png", "image/png")
    } }
    document = @user.family.tax_documents.find_by!(name: "profile_image.png")
    assert_equal [ review ], document.tags.to_a

    other = create_document(users(:family_member))
    other.tags << review
    get tax_documents_path(financial_year: 2026, tag_id: review.id)
    assert_response :success
    assert_select "#tax-document-#{document.id}", count: 1
    assert_select "#tax-document-#{other.id}", count: 0

    patch tax_document_path(document), params: { tax_document: { tag_ids: [ "" ] } }
    assert_empty document.reload.tags
    assert_equal @entity, document.financial_entity
    get tax_documents_path(financial_year: 2026, tag_id: review.id)
    assert_select "#tax-document-#{document.id}", count: 0
  end

  test "another user or family cannot view, change or download a private document" do
    other = users(:family_member)
    document = create_document(other)

    get tax_documents_path(financial_year: 2026)
    assert_select "#tax-document-#{document.id}", count: 0
    get download_tax_document_path(document)
    assert_response :not_found
    patch tax_document_path(document), params: { tax_document: { name: "Changed" } }
    assert_response :not_found
    assert_equal "Private statement", document.reload.name

    foreign_entity = users(:empty).family.financial_entities.create!(name: "Foreign", kind: "personal")
    post tax_documents_path, params: { tax_document: {
      financial_year: 2026, financial_entity_id: foreign_entity.id,
      file: fixture_file_upload("profile_image.png", "image/png")
    } }
    assert_response :not_found
  end

  private

    def create_document(user)
      user.family.tax_documents.create!(user:, name: "Private statement", financial_year: 2026,
        file: { io: StringIO.new("private"), filename: "private.pdf", content_type: "application/pdf" })
    end
end
