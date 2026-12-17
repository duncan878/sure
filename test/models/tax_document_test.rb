require "test_helper"

class TaxDocumentTest < ActiveSupport::TestCase
  test "a tax document keeps its original file and only accepts a family entity" do
    user = users(:family_admin)
    document = user.family.tax_documents.new(user:, name: "Income statement", financial_year: 2026,
      tax_category_code: "employment_income")
    document.file.attach(io: StringIO.new("statement bytes"), filename: "statement.pdf", content_type: "application/pdf")

    assert document.valid?
    document.save!
    assert_equal "statement bytes", document.file.download

    document.financial_entity = users(:empty).family.financial_entities.create!(name: "Other", kind: "personal")
    assert_not document.valid?
    assert document.errors[:financial_entity].present?

    document.financial_entity = nil
    document.tax_category_code = "unknown"
    assert_not document.valid?
  end

  test "documents are visible only to their uploader" do
    admin = users(:family_admin)
    member = users(:family_member)
    document = admin.family.tax_documents.create!(user: member, name: "Private statement", financial_year: 2026,
      file: { io: StringIO.new("private"), filename: "private.pdf", content_type: "application/pdf" })

    assert_includes TaxDocument.visible_to(member), document
    assert_not_includes TaxDocument.visible_to(admin), document
  end
end
