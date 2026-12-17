require "test_helper"

class Family::TaxEvidencePackageTest < ActiveSupport::TestCase
  setup do
    @user = users(:family_admin)
    @family = @user.family
    @entity = @family.financial_entities.create!(name: "Workshop", kind: "business")
    @transaction = transactions(:one)
    @transaction.update!(financial_entity: @entity, tax_category_code: "business_other")
    @transaction.entry.update!(date: Date.new(2026, 8, 10))
  end

  test "exports accessible originals and classifications without another member's private paper" do
    payer = @family.financial_entities.create!(name: "Personal payer", kind: "personal")
    @transaction.entry.account.update!(owner_financial_entity: payer)
    review = @family.tags.create!(name: "Tax: Review")
    @transaction.tags << review
    @transaction.attachments.attach(io: StringIO.new("invoice bytes"), filename: "invoice.pdf",
      content_type: "application/pdf")
    receipt = create_receipt(name: "=SUM(1,1)", date: Date.new(2026, 8, 11), bytes: "receipt bytes")
    receipt.update!(supplier_abn: "51 824 753 556")
    receipt.tags << review
    document = create_document(@user, name: "Workshop statement", bytes: "statement bytes")
    document.tags << review
    private_document = create_document(users(:family_member), name: "Milly private", bytes: "private bytes")
    private_document.tags << review
    create_receipt(name: "Last year", date: Date.new(2026, 6, 30), bytes: "prior bytes")

    report = Family::TaxEvidenceReport.new(family: @family, user: @user, start_year: 2026,
      entity: @entity, tag: review)
    Zip::File.open_buffer(Family::TaxEvidencePackage.new(report:, code: "business_other").generate) do |zipfile|
      transactions = CSV.parse(zipfile.read("transactions.csv"), headers: true)
      receipts = CSV.parse(zipfile.read("receipts.csv"), headers: true)
      documents = CSV.parse(zipfile.read("tax_documents.csv"), headers: true)
      attachments = CSV.parse(zipfile.read("transaction_attachments.csv"), headers: true)

      assert_equal [ @transaction.id ], transactions.map { |row| row.fetch("transaction_id") }
      assert_equal "Personal payer", transactions.first.fetch("payment_account_owner_entity")
      assert_equal [ receipt.id ], receipts.map { |row| row.fetch("receipt_id") }
      assert_equal "'=SUM(1,1)", receipts.first.fetch("name")
      assert_equal "51824753556", receipts.first.fetch("supplier_abn")
      assert_equal "receipt bytes", zipfile.read(receipts.first.fetch("evidence_path"))
      assert_equal Digest::SHA256.hexdigest("receipt bytes"), receipts.first.fetch("sha256")
      assert_equal [ document.id ], documents.map { |row| row.fetch("document_id") }
      assert_equal "statement bytes", zipfile.read(documents.first.fetch("evidence_path"))
      assert_equal 1, attachments.length
      assert_equal "invoice bytes", zipfile.read(attachments.first.fetch("evidence_path"))
      assert_nil zipfile.find_entry("evidence/tax_documents/#{private_document.id}.pdf")
      assert_match(/recorded gross amounts/, zipfile.read("README.txt"))
    end
  end

  test "full individual package includes linked sole trader evidence but filtered package stays individual" do
    individual = @family.financial_entities.create!(name: "Alex", kind: "personal")
    @entity.update!(sole_trader_tax_owner: individual)
    unrelated_business = @family.financial_entities.create!(name: "Unrelated business", kind: "business")
    business_receipt = create_receipt(name: "Workshop supplies", date: Date.new(2026, 8, 11), bytes: "business receipt")
    personal_receipt = create_receipt(name: "Personal evidence", date: Date.new(2026, 8, 12), bytes: "personal receipt")
    personal_receipt.update!(financial_entity: individual, tax_category_code: nil)
    unrelated_receipt = create_receipt(name: "Other activity", date: Date.new(2026, 8, 13), bytes: "other receipt")
    unrelated_receipt.update!(financial_entity: unrelated_business)
    business_document = create_document(@user, name: "Business statement", bytes: "business document")
    private_document = create_document(users(:family_member), name: "Private statement", bytes: "private document")
    @transaction.attachments.attach(io: StringIO.new("business invoice"), filename: "invoice.pdf",
      content_type: "application/pdf")

    report = Family::TaxEvidenceReport.new(family: @family, user: @user, start_year: 2026, entity: individual)
    Zip::File.open_buffer(Family::TaxEvidencePackage.new(report:).generate) do |zipfile|
      transactions = CSV.parse(zipfile.read("transactions.csv"), headers: true)
      receipts = CSV.parse(zipfile.read("receipts.csv"), headers: true)
      documents = CSV.parse(zipfile.read("tax_documents.csv"), headers: true)
      attachments = CSV.parse(zipfile.read("transaction_attachments.csv"), headers: true)
      links = CSV.parse(zipfile.read("linked_sole_trader_businesses.csv"), headers: true)

      assert_equal [ @transaction.id ], transactions.map { |row| row.fetch("transaction_id") }
      assert_equal @entity.name, transactions.first.fetch("activity_entity")
      assert_equal [ business_receipt.id, personal_receipt.id ].sort, receipts.map { |row| row.fetch("receipt_id") }.sort
      assert_equal "business receipt", zipfile.read(receipts.find { |row| row["receipt_id"] == business_receipt.id }.fetch("evidence_path"))
      assert_equal [ business_document.id ], documents.map { |row| row.fetch("document_id") }
      assert_equal "business document", zipfile.read(documents.first.fetch("evidence_path"))
      assert_nil zipfile.find_entry("evidence/tax_documents/#{private_document.id}.pdf")
      assert_equal "business invoice", zipfile.read(attachments.first.fetch("evidence_path"))
      assert_equal [ individual.id, individual.name, @entity.id, @entity.name ], links.first.fields
      assert_equal 1, links.length
      assert_not_includes receipts.map { |row| row.fetch("receipt_id") }, unrelated_receipt.id
      assert_match(/not taxable profit/, zipfile.read("README.txt"))
    end

    Zip::File.open_buffer(Family::TaxEvidencePackage.new(report:, code: "business_other").generate) do |zipfile|
      assert_empty CSV.parse(zipfile.read("transactions.csv"), headers: true)
      assert_nil zipfile.find_entry("linked_sole_trader_businesses.csv")
    end
  end

  test "includes property evidence for a legal owner even when activity has no entity" do
    owner = @family.financial_entities.create!(name: "Property owner", kind: "personal")
    property = accounts(:property)
    period = @family.property_ownership_periods.create!(property_account: property, financial_entity: owner,
      share_bps: 10_000, start_on: Date.new(2026, 7, 1), source_ref: "Title deed")
    receipt = @family.receipts.create!(user: @user, name: "House supplies", property_account: property,
      purchased_on: Date.new(2026, 8, 12), recorded_amount: 25, amount_currency: "AUD",
      tax_category_code: "rental_repairs", deductible_use_percentage: 40,
      file: { io: StringIO.new("house bytes"), filename: "house.png", content_type: "image/png" })

    report = Family::TaxEvidenceReport.new(family: @family, user: @user, start_year: 2026, entity: owner)
    Zip::File.open_buffer(Family::TaxEvidencePackage.new(report:, code: "rental_repairs").generate) do |zipfile|
      receipt_row = CSV.parse(zipfile.read("receipts.csv"), headers: true).find do |row|
        row.fetch("receipt_id") == receipt.id
      end
      owner_row = CSV.parse(zipfile.read("property_ownership.csv"), headers: true).find do |row|
        row.fetch("receipt_id") == receipt.id
      end

      assert receipt_row
      assert_equal "house bytes", zipfile.read(receipt_row.fetch("evidence_path"))
      assert_equal "Property owner", owner_row.fetch("owner_entity")
      assert_equal period.id, owner_row.fetch("ownership_period_id")
      assert_equal "2026-07-01", owner_row.fetch("ownership_start_on")
      assert_equal "", owner_row.fetch("ownership_end_on")
      assert_equal "Title deed", owner_row.fetch("ownership_source_ref")
      assert_equal "100.0", owner_row.fetch("ownership_percent")
      assert_equal "25.0", owner_row.fetch("owner_gross_aud")
      assert_equal "10.0", owner_row.fetch("owner_recorded_use_aud")
      assert_equal "ready", owner_row.fetch("status")
    end
  end

  test "exports a direct property transaction and its attachment for a legal owner" do
    owner = @family.financial_entities.create!(name: "House owner", kind: "personal")
    property = accounts(:property)
    @family.property_ownership_periods.create!(property_account: property, financial_entity: owner,
      share_bps: 10_000, start_on: Date.new(2026, 7, 1))
    @transaction.entry.update!(amount: 25, currency: "AUD")
    @transaction.update!(property_account: property, tax_category_code: "rental_repairs",
      deductible_use_percentage: 40)
    @transaction.attachments.attach(io: StringIO.new("house invoice"), filename: "invoice.pdf",
      content_type: "application/pdf")

    report = Family::TaxEvidenceReport.new(family: @family, user: @user, start_year: 2026, entity: owner)
    Zip::File.open_buffer(Family::TaxEvidencePackage.new(report:, code: "rental_repairs").generate) do |zipfile|
      transaction_row = CSV.parse(zipfile.read("transactions.csv"), headers: true)
        .find { |row| row["transaction_id"] == @transaction.id }
      property_row = CSV.parse(zipfile.read("property_ownership.csv"), headers: true)
        .find { |row| row["linked_transaction_id"] == @transaction.id }

      assert transaction_row
      assert property_row
      assert_equal "", property_row.fetch("receipt_id")
      assert_equal "House owner", property_row.fetch("owner_entity")
      assert_equal "25.0", property_row.fetch("owner_gross_aud")
      assert_equal "10.0", property_row.fetch("owner_recorded_use_aud")
      assert_equal "house invoice", zipfile.read(property_row.fetch("evidence_path"))
    end
  end

  private

    def create_receipt(name:, date:, bytes:)
      @family.receipts.create!(user: @user, name:, purchased_on: date, financial_entity: @entity,
        tax_category_code: "business_other", file: { io: StringIO.new(bytes), filename: "receipt.png",
          content_type: "image/png" })
    end

    def create_document(user, name:, bytes:)
      @family.tax_documents.create!(user:, financial_entity: @entity, name:, financial_year: 2026,
        tax_category_code: "business_other", file: { io: StringIO.new(bytes), filename: "paper.pdf",
          content_type: "application/pdf" })
    end
end
