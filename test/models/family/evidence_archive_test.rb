require "test_helper"

class Family::EvidenceArchiveTest < ActiveSupport::TestCase
  setup do
    @source = families(:dylan_family)
    @source_user = users(:family_admin)
    @target = families(:empty)
    @target_user = users(:empty)
  end

  test "tax document and private classification survive export and restore" do
    entity = @source.financial_entities.create!(name: "Individual tax", kind: "personal")
    review_tag = @source.tags.create!(name: "Tax: Review")
    document = @source.tax_documents.create!(user: @source_user, financial_entity: entity,
      name: "Income statement", financial_year: 2026, tax_category_code: "employment_income",
      document_on: Date.new(2027, 7, 20), notes: "For 2026–27 return",
      file: { io: StringIO.new("income statement bytes"), filename: "income.pdf", content_type: "application/pdf" })
    document.tags << review_tag

    Zip::File.open_buffer(Family::DataExporter.new(@source).generate_export) do |zipfile|
      manifest = JSON.parse(zipfile.read(Family::EvidenceArchive::MANIFEST_PATH))
      row = manifest.fetch("tax_documents").sole
      assert_equal 17, manifest.fetch("version")
      assert_equal document.id, row.fetch("id")
      assert_equal [ review_tag.id ], row.fetch("tag_ids")
      assert_equal "income statement bytes", zipfile.read("evidence/tax_documents/#{document.id}")

      document.destroy!
      restored = Family::EvidenceArchive.new(@target).import_from(zipfile, user: @target_user)
      assert_equal 1, restored[:tax_documents_created]
      assert_equal 1, restored[:tax_document_uploaders_reassigned]
      imported = @target.tax_documents.find(document.id)
      assert_equal @target_user, imported.user
      assert_equal "Individual tax", imported.financial_entity.name
      assert_equal 2026, imported.financial_year
      assert_equal "employment_income", imported.tax_category_code
      assert_equal [ "Tax: Review" ], imported.tags.pluck(:name)
      assert_equal Date.new(2027, 7, 20), imported.document_on
      assert_equal "income statement bytes", imported.file.download

      again = Family::EvidenceArchive.new(@target).import_from(zipfile, user: @target_user)
      assert_equal 1, again[:tax_documents_existing]
      assert_equal 1, @target.tax_documents.where(id: document.id).count
    end
  end

  test "imports existing version 13 tax documents without tags" do
    document = @source.tax_documents.create!(user: @source_user, name: "Earlier tax paper",
      financial_year: 2026, file: { io: StringIO.new("earlier"), filename: "earlier.pdf", content_type: "application/pdf" })
    export = Family::DataExporter.new(@source).generate_export
    legacy = Zip::OutputStream.write_buffer do |output|
      Zip::File.open_buffer(export) do |input|
        input.each do |entry|
          output.put_next_entry(entry.name)
          if entry.name == Family::EvidenceArchive::MANIFEST_PATH
            manifest = JSON.parse(input.read(entry.name))
            manifest["version"] = 13
            manifest.fetch("tax_documents").each { |row| row.delete("tag_ids") }
            output.write(manifest.to_json)
          else
            output.write(input.read(entry.name))
          end
        end
      end
    end

    document.destroy!
    Zip::File.open_buffer(legacy) do |zipfile|
      result = Family::EvidenceArchive.new(@target).import_from(zipfile, user: @target_user)
      assert_equal 1, result[:tax_documents_created]
      assert_empty @target.tax_documents.find(document.id).tags
    end
  end

  test "family export carries receipt bytes and imports them without reentry" do
    entity = @source.financial_entities.create!(name: "Household evidence", kind: "household")
    account = accounts(:depository)
    account.update!(financial_entity: entity)
    transaction = transactions(:one)
    transaction.update!(financial_entity: entity, tax_category_code: "business_repairs", deductible_use_percentage: 75)
    receipt = create_receipt(@source, @source_user, entity, transaction, "portable receipt bytes")
    receipt.update!(category: categories(:food_and_drink), recorded_amount: BigDecimal("42.35"), amount_currency: "AUD",
                    gst_shown_amount_aud: BigDecimal("3.85"), deductible_use_percentage: BigDecimal("75"),
                    property_account: accounts(:property), tax_category_code: "business_repairs",
                    supplier_abn: "51 824 753 556", source_key: "gmail:#{'a' * 64}")
    receipt.tags << tags(:one)
    original_created_at = receipt.created_at

    export = Family::DataExporter.new(@source).generate_export

    Zip::File.open_buffer(export) do |zipfile|
      manifest = JSON.parse(zipfile.read(Family::EvidenceArchive::MANIFEST_PATH))
      assert_equal 17, manifest.fetch("version")
      assert_equal @source.id, manifest.fetch("source_family_id")
      assert_equal [ receipt.id ], manifest.fetch("receipts").map { |row| row.fetch("id") }
      assert_equal "42.35", manifest.fetch("receipts").first.fetch("recorded_amount")
      assert_equal "AUD", manifest.fetch("receipts").first.fetch("amount_currency")
      assert_equal "3.85", manifest.fetch("receipts").first.fetch("gst_shown_amount_aud")
      assert_equal "51824753556", manifest.fetch("receipts").first.fetch("supplier_abn")
      assert_equal "gmail:#{'a' * 64}", manifest.fetch("receipts").first.fetch("source_key")
      assert_equal "75.0", manifest.fetch("receipts").first.fetch("deductible_use_percentage")
      assert_equal "Food & Drink", manifest.fetch("receipts").first.fetch("category_name")
      assert_equal "business_repairs", manifest.fetch("receipts").first.fetch("tax_category_code")
      assert_equal [ { "transaction_id" => transaction.id, "tax_category_code" => "business_repairs" } ],
        manifest.fetch("transaction_tax_categories")
      assert_equal [ { "transaction_id" => transaction.id, "deductible_use_percentage" => "75.0" } ],
        manifest.fetch("transaction_deductible_uses")
      assert_equal accounts(:property).id, manifest.fetch("receipts").first.fetch("property_account_id")
      assert_equal [ tags(:one).id ], manifest.fetch("receipts").first.fetch("tag_ids")
      assert_includes manifest.fetch("tags").map { |row| row.fetch("id") }, tags(:one).id
      assert_equal "portable receipt bytes", zipfile.read("evidence/receipts/#{receipt.id}")
      assert_equal [ account.id ], manifest.fetch("account_assignments").map { |row| row.fetch("account_id") }
      assert_equal [ transaction.id ], manifest.fetch("transaction_assignments").map { |row| row.fetch("transaction_id") }

      receipt.destroy!
      result = Family::EvidenceArchive.new(@target).import_from(zipfile, user: @target_user)

      assert_equal 1, result[:entities_created]
      assert_equal 1, result[:receipts_created]
      assert_operator result[:tags_created], :>=, 1
      assert_equal 1, result[:account_assignments_unresolved]
      assert_equal [ account.id ], result[:unresolved_account_ids]
      assert_equal 1, result[:transaction_assignments_unresolved]
      assert_equal [ transaction.id ], result[:unresolved_transaction_ids]
      assert_equal 1, result[:transaction_tax_categories_unresolved]
      assert_equal 1, result[:receipt_matches_unresolved]
      assert_equal [ receipt.id ], result[:receipts_with_unresolved_matches]
      assert_equal 1, result[:receipt_uploaders_reassigned]
      assert_equal 1, result[:receipt_properties_unresolved]
      assert_equal [ receipt.id ], result[:receipts_with_unresolved_properties]

      imported = @target.receipts.find(receipt.id)
      assert_equal @target_user, imported.user
      assert_equal "Household evidence", imported.financial_entity.name
      assert_nil imported.transaction_id
      assert_equal "portable receipt bytes", imported.file.download
      assert_equal original_created_at.to_i, imported.created_at.to_i
      assert_equal Date.new(2026, 7, 1), imported.purchased_on
      assert_equal "Synthetic purchase", imported.notes
      assert_equal BigDecimal("42.35"), imported.recorded_amount
      assert_equal "AUD", imported.amount_currency
      assert_equal BigDecimal("3.85"), imported.gst_shown_amount_aud
      assert_equal "51824753556", imported.supplier_abn
      assert_equal BigDecimal("75"), imported.deductible_use_percentage
      assert_equal "business_repairs", imported.tax_category_code
      assert_equal "Food & Drink", imported.category.name
      assert_nil imported.property_account_id
      assert_equal [ tags(:one).name ], imported.tags.pluck(:name)

      again = Family::EvidenceArchive.new(@target).import_from(zipfile, user: @target_user)
      assert_equal 0, again[:receipts_created]
      assert_equal 1, again[:receipts_existing]
      assert_operator again[:tags_existing], :>=, 1
      assert_equal 1, @target.receipts.where(id: receipt.id).count
    end
  end

  test "sole trader tax owner survives export and restores to the mapped individual" do
    individual = @source.financial_entities.create!(name: "Alex", kind: "personal")
    business = @source.financial_entities.create!(name: "Workshop", kind: "business",
      sole_trader_tax_owner: individual)

    Zip::File.open_buffer(Family::DataExporter.new(@source).generate_export) do |zipfile|
      manifest = JSON.parse(zipfile.read(Family::EvidenceArchive::MANIFEST_PATH))
      business_row = manifest.fetch("financial_entities").find { |row| row.fetch("id") == business.id }
      assert_equal individual.id, business_row.fetch("sole_trader_tax_owner_id")

      Family::EvidenceArchive.new(@target).import_from(zipfile, user: @target_user)
      restored_individual = @target.financial_entities.find_by!(name: "Alex")
      restored_business = @target.financial_entities.find_by!(name: "Workshop")
      assert_equal restored_individual, restored_business.sole_trader_tax_owner
      assert_not_equal individual.id, restored_individual.id

      Family::EvidenceArchive.new(@target).import_from(zipfile, user: @target_user)
      assert_equal restored_individual, restored_business.reload.sole_trader_tax_owner

      other = @target.financial_entities.create!(name: "Other individual", kind: "personal")
      restored_business.update!(sole_trader_tax_owner: other)
      assert_raises(Family::EvidenceArchive::Error) do
        Family::EvidenceArchive.new(@target).import_from(zipfile, user: @target_user)
      end
      assert_equal other, restored_business.reload.sole_trader_tax_owner
    end
  end

  test "a mapped property link and receipt file survive an evidence archive restore" do
    source_property = accounts(:property)
    receipt = create_receipt(@source, @source_user, nil, nil, "house evidence bytes")
    receipt.update!(property_account: source_property)
    target_property = @target.accounts.create!(
      name: "Restored house", accountable: Property.new, balance: 0, currency: "AUD")
    session = @target.import_sessions.create!(import_type: "SureImport", status: :complete)
    session.source_mappings.create!(
      family: @target, source_type: "Account", source_id: source_property.id, target: target_property)

    Zip::File.open_buffer(Family::DataExporter.new(@source).generate_export) do |zipfile|
      receipt.destroy!
      result = Family::EvidenceArchive.new(@target).import_from(zipfile, user: @target_user, import_session: session)

      assert_equal 0, result[:receipt_properties_unresolved]
      restored = @target.receipts.find(receipt.id)
      assert_equal target_property, restored.property_account
      assert_equal "house evidence bytes", restored.file.download
    end
  end

  test "ownership history survives an archive round trip after its property is mapped" do
    source_property = accounts(:property)
    owner = @source.financial_entities.create!(name: "Alex owner", kind: "personal")
    period = @source.property_ownership_periods.create!(
      property_account: source_property, financial_entity: owner, share_bps: 5000,
      start_on: Date.new(2020, 1, 1), source_ref: "Synthetic title reference")
    export = Family::DataExporter.new(@source).generate_export
    period.destroy!

    Zip::File.open_buffer(export) do |zipfile|
      manifest = JSON.parse(zipfile.read(Family::EvidenceArchive::MANIFEST_PATH))
      assert_equal period.id, manifest.fetch("property_ownership_periods").first.fetch("id")

      unresolved = Family::EvidenceArchive.new(@target).import_from(zipfile, user: @target_user)
      assert_equal 1, unresolved[:ownership_periods_unresolved]
      assert_equal [ period.id ], unresolved[:unresolved_ownership_period_ids]

      target_property = @target.accounts.create!(
        name: "Restored house", accountable: Property.new, balance: 0, currency: "AUD")
      session = @target.import_sessions.create!(import_type: "SureImport", status: :complete)
      session.source_mappings.create!(
        family: @target, source_type: "Account", source_id: source_property.id, target: target_property)

      restored = Family::EvidenceArchive.new(@target).import_from(zipfile, user: @target_user, import_session: session)
      assert_equal 1, restored[:ownership_periods_created]
      imported = @target.property_ownership_periods.find(period.id)
      assert_equal target_property, imported.property_account
      assert_equal "Alex owner", imported.financial_entity.name
      assert_equal 5000, imported.share_bps
      assert_equal Date.new(2020, 1, 1), imported.start_on
      assert_equal "Synthetic title reference", imported.source_ref

      again = Family::EvidenceArchive.new(@target).import_from(zipfile, user: @target_user, import_session: session)
      assert_equal 1, again[:ownership_periods_existing]
    end
  end

  test "direct transaction property survives an archive round trip with account and transaction mappings" do
    source_property = accounts(:property)
    source_transaction = transactions(:one)
    source_transaction.update!(property_account: source_property)
    target_property = @target.accounts.create!(name: "Restored property", accountable: Property.new,
      balance: 0, currency: "AUD")
    target_payment = @target.accounts.create!(name: "Restored payment account", accountable: Depository.new,
      balance: 0, currency: "AUD")
    target_transaction = target_payment.entries.create!(name: "Purchase", date: Date.new(2026, 8, 1),
      amount: 25, currency: "AUD", entryable: Transaction.new).transaction
    session = @target.import_sessions.create!(import_type: "SureImport", status: :complete)
    session.source_mappings.create!(family: @target, source_type: "Account", source_id: source_property.id,
      target: target_property)
    session.source_mappings.create!(family: @target, source_type: "Transaction", source_id: source_transaction.id,
      target: target_transaction)

    Zip::File.open_buffer(Family::DataExporter.new(@source).generate_export) do |zipfile|
      manifest = JSON.parse(zipfile.read(Family::EvidenceArchive::MANIFEST_PATH))
      assert_equal [ { "transaction_id" => source_transaction.id,
        "property_account_id" => source_property.id } ], manifest.fetch("transaction_property_assignments")

      result = Family::EvidenceArchive.new(@target).import_from(zipfile, user: @target_user,
        import_session: session)
      assert_equal 1, result[:transaction_properties_applied]
      assert_equal target_property, target_transaction.reload.property_account

      again = Family::EvidenceArchive.new(@target).import_from(zipfile, user: @target_user,
        import_session: session)
      assert_equal 0, again[:transaction_properties_applied]
      assert_equal target_property, target_transaction.reload.property_account
    end
  end

  test "imports a previous evidence archive without confirmed receipt totals" do
    receipt = create_receipt(@source, @source_user, nil, nil, "older receipt bytes")
    export = Family::DataExporter.new(@source).generate_export
    legacy = Zip::OutputStream.write_buffer do |output|
      Zip::File.open_buffer(export) do |input|
        input.each do |entry|
          output.put_next_entry(entry.name)
          if entry.name == Family::EvidenceArchive::MANIFEST_PATH
            manifest = JSON.parse(input.read(entry.name))
            manifest["version"] = 4
            manifest.except!("tags")
            manifest["financial_entities"].each { |row| row.delete("sole_trader_tax_owner_id") }
            manifest["receipts"].each do |row|
              row.except!("recorded_amount", "amount_currency", "gst_shown_amount_aud", "deductible_use_percentage", "tag_ids", "supplier_abn")
            end
            output.write(manifest.to_json)
          else
            output.write(input.read(entry.name))
          end
        end
      end
    end

    receipt.destroy!
    Zip::File.open_buffer(legacy) do |zipfile|
      Family::EvidenceArchive.new(@target).import_from(zipfile, user: @target_user)
    end

    imported = @target.receipts.find(receipt.id)
    assert_nil imported.recorded_amount
    assert_equal "AUD", imported.amount_currency
    assert_equal "older receipt bytes", imported.file.download
  end

  test "an older archive restores an unambiguous matched receipt percentage" do
    transaction = transactions(:one)
    receipt = create_receipt(@source, @source_user, nil, transaction, "legacy percentage bytes")
    receipt.update!(deductible_use_percentage: 75)
    export = Family::DataExporter.new(@source).generate_export
    legacy = Zip::OutputStream.write_buffer do |output|
      Zip::File.open_buffer(export) do |input|
        input.each do |entry|
          output.put_next_entry(entry.name)
          if entry.name == Family::EvidenceArchive::MANIFEST_PATH
            manifest = JSON.parse(input.read(entry.name))
            manifest["version"] = 10
            manifest.delete("transaction_deductible_uses")
            manifest["financial_entities"].each { |row| row.delete("sole_trader_tax_owner_id") }
            output.write(manifest.to_json)
          else
            output.write(input.read(entry.name))
          end
        end
      end
    end

    Zip::File.open_buffer(legacy) do |zipfile|
      Family::EvidenceArchive.new(@source).import_from(zipfile, user: @source_user)
    end

    assert_equal BigDecimal("75"), transaction.reload.deductible_use_percentage
    assert_equal BigDecimal("75"), receipt.reload.deductible_use_percentage
  end

  test "missing evidence bytes reject the archive before creating entities" do
    entity = @source.financial_entities.create!(name: "Household evidence", kind: "household")
    create_receipt(@source, @source_user, entity, nil, "receipt bytes")
    export = Family::DataExporter.new(@source).generate_export
    manifest = nil
    Zip::File.open_buffer(export) { |zipfile| manifest = zipfile.read(Family::EvidenceArchive::MANIFEST_PATH) }
    broken = Zip::OutputStream.write_buffer do |zipfile|
      zipfile.put_next_entry(Family::EvidenceArchive::MANIFEST_PATH)
      zipfile.write(manifest)
    end

    Zip::File.open_buffer(broken) do |zipfile|
      assert_raises(Family::EvidenceArchive::Error) do
        Family::EvidenceArchive.new(@target).import_from(zipfile, user: @target_user)
      end
    end
    assert_not @target.financial_entities.exists?(name: "Household evidence")
    assert_equal 0, @target.receipts.count
  end

  test "uses completed Sure import mappings for account and transaction allocations" do
    entity = @source.financial_entities.create!(name: "Business activity", kind: "business")
    source_transaction = transactions(:one)
    source_account = source_transaction.entry.account
    source_account.update!(financial_entity: entity)
    source_account.update!(owner_financial_entity: entity)
    source_transaction.update!(financial_entity: entity, tax_category_code: "business_repairs", deductible_use_percentage: 75)
    receipt = create_receipt(@source, @source_user, entity, source_transaction, "mapped receipt bytes")
    receipt.update!(tax_category_code: "business_repairs")

    target_account = @target.accounts.create!(
      name: "Imported account", accountable: Depository.new, balance: 0, currency: "USD"
    )
    target_transaction = target_account.entries.create!(
      name: "Imported purchase", date: Date.new(2026, 7, 1), amount: 12,
      currency: "USD", entryable: Transaction.new
    ).transaction
    session = @target.import_sessions.create!(import_type: "SureImport", status: :complete)
    session.source_mappings.create!(family: @target, source_type: "Account", source_id: source_account.id, target: target_account)
    session.source_mappings.create!(family: @target, source_type: "Transaction", source_id: source_transaction.id, target: target_transaction)

    export = Family::DataExporter.new(@source).generate_export
    receipt.destroy!
    Zip::File.open_buffer(export) do |zipfile|
      result = Family::EvidenceArchive.new(@target).import_from(zipfile, user: @target_user, import_session: session)

      assert_equal 1, result[:account_assignments_applied]
      assert_equal 1, result[:account_owner_assignments_applied]
      assert_equal 1, result[:transaction_assignments_applied]
      assert_equal 1, result[:transaction_tax_categories_applied]
      assert_equal 1, result[:transaction_deductible_uses_applied]
      assert_equal 0, result[:receipt_matches_unresolved]
      assert_equal "Business activity", target_account.reload.financial_entity.name
      assert_equal "Business activity", target_account.reload.owner_financial_entity.name
      assert_equal "Business activity", target_transaction.reload.financial_entity.name
      assert_equal "business_repairs", target_transaction.tax_category_code
      assert_equal BigDecimal("75"), target_transaction.deductible_use_percentage
      assert_equal target_transaction, @target.receipts.find(receipt.id).matched_transaction
      assert_equal "business_repairs", @target.receipts.find(receipt.id).tax_category_code
    end
  end

  test "does not silently replace an existing receipt with changed metadata" do
    original = create_receipt(@source, @source_user, nil, nil, "same evidence bytes")
    export = Family::DataExporter.new(@source).generate_export
    original.destroy!

    changed = @target.receipts.new(
      id: original.id, user: @target_user, name: "Test receipt",
      purchased_on: Date.new(2026, 7, 1), notes: "Changed after import"
    )
    changed.file.attach(io: StringIO.new("same evidence bytes"), filename: "receipt.png", content_type: "image/png")
    changed.save!

    Zip::File.open_buffer(export) do |zipfile|
      assert_raises(Family::EvidenceArchive::Error) do
        Family::EvidenceArchive.new(@target).import_from(zipfile, user: @target_user)
      end
    end
    assert_equal "Changed after import", @target.receipts.find(original.id).notes
  end

  test "exports only the selected family's receipt evidence" do
    entity = @source.financial_entities.create!(name: "Household evidence", kind: "household")
    own = create_receipt(@source, @source_user, entity, nil, "family one bytes")
    foreign = create_receipt(@target, @target_user, nil, nil, "family two bytes")

    Zip::File.open_buffer(Family::DataExporter.new(@source).generate_export) do |zipfile|
      manifest = JSON.parse(zipfile.read(Family::EvidenceArchive::MANIFEST_PATH))
      assert_equal [ own.id ], manifest.fetch("receipts").map { |row| row.fetch("id") }
      assert_nil zipfile.find_entry("evidence/receipts/#{foreign.id}")
    end
  end

  test "rejects an uploader outside the target family" do
    create_receipt(@source, @source_user, nil, nil, "receipt bytes")

    Zip::File.open_buffer(Family::DataExporter.new(@source).generate_export) do |zipfile|
      assert_raises(Family::EvidenceArchive::Error) do
        Family::EvidenceArchive.new(@target).import_from(zipfile, user: @source_user)
      end
    end
    assert_equal 0, @target.receipts.count
  end

  test "transaction attachments retain bytes and follow completed Sure import mappings" do
    source_transaction = transactions(:one)
    source_transaction.attachments.attach(
      io: StringIO.new("original invoice bytes"), filename: "invoice.pdf", content_type: "application/pdf"
    )
    source_attachment_id = source_transaction.attachments.first.id
    target_account = @target.accounts.create!(
      name: "Imported account", accountable: Depository.new, balance: 0, currency: "USD"
    )
    target_transaction = target_account.entries.create!(
      name: "Imported purchase", date: Date.new(2026, 7, 1), amount: 12,
      currency: "USD", entryable: Transaction.new
    ).transaction
    session = @target.import_sessions.create!(import_type: "SureImport", status: :complete)
    session.source_mappings.create!(family: @target, source_type: "Transaction", source_id: source_transaction.id, target: target_transaction)

    Zip::File.open_buffer(Family::DataExporter.new(@source).generate_export) do |zipfile|
      manifest = JSON.parse(zipfile.read(Family::EvidenceArchive::MANIFEST_PATH))
      assert_equal 17, manifest.fetch("version")
      assert_equal "original invoice bytes", zipfile.read("evidence/transaction_attachments/#{source_attachment_id}")

      result = Family::EvidenceArchive.new(@target).import_from(zipfile, user: @target_user, import_session: session)
      assert_equal 1, result[:transaction_attachments_created]
      assert_equal "original invoice bytes", target_transaction.reload.attachments.first.download

      again = Family::EvidenceArchive.new(@target).import_from(zipfile, user: @target_user, import_session: session)
      assert_equal 1, again[:transaction_attachments_existing]
      assert_equal 1, target_transaction.reload.attachments.count
    end
  end

  test "missing transaction attachment bytes reject archive before changing target" do
    source_transaction = transactions(:one)
    source_transaction.attachments.attach(
      io: StringIO.new("invoice bytes"), filename: "invoice.pdf", content_type: "application/pdf"
    )
    manifest = nil
    Zip::File.open_buffer(Family::DataExporter.new(@source).generate_export) do |zipfile|
      manifest = zipfile.read(Family::EvidenceArchive::MANIFEST_PATH)
    end
    broken = Zip::OutputStream.write_buffer do |zipfile|
      zipfile.put_next_entry(Family::EvidenceArchive::MANIFEST_PATH)
      zipfile.write(manifest)
    end

    Zip::File.open_buffer(broken) do |zipfile|
      assert_raises(Family::EvidenceArchive::Error) do
        Family::EvidenceArchive.new(@target).import_from(zipfile, user: @target_user)
      end
    end
    assert_equal 0, @target.financial_entities.count
  end

  test "statement and family document files restore with their account and statement links" do
    source_account = accounts(:depository)
    statement = AccountStatement.create_from_upload!(
      family: @source, account: source_account,
      file: uploaded_file(filename: "statement.csv", content_type: "text/csv", content: "date,amount\n2026-07-01,12\n")
    )
    document = @source.family_documents.create!(
      filename: "notes.txt", content_type: "text/plain", file_size: 13,
      status: "ready", account_statement: statement, metadata: { "type" => "family_notes" }
    )
    document.file.attach(io: StringIO.new("private notes"), filename: "notes.txt", content_type: "text/plain")
    statement_id = statement.id
    document_id = document.id

    target_account = @target.accounts.create!(
      name: "Imported account", accountable: Depository.new, balance: 0, currency: "USD"
    )
    session = @target.import_sessions.create!(import_type: "SureImport", status: :complete)
    session.source_mappings.create!(family: @target, source_type: "Account", source_id: source_account.id, target: target_account)

    Zip::File.open_buffer(Family::DataExporter.new(@source).generate_export) do |zipfile|
      assert_equal "date,amount\n2026-07-01,12\n", zipfile.read("evidence/account_statements/#{statement_id}")
      assert_equal "private notes", zipfile.read("evidence/family_documents/#{document_id}")
      document.destroy!
      statement.destroy!

      result = Family::EvidenceArchive.new(@target).import_from(zipfile, user: @target_user, import_session: session)
      assert_equal 1, result[:statements_created]
      assert_equal 1, result[:family_documents_created]
      restored_statement = @target.account_statements.find(statement_id)
      restored_document = @target.family_documents.find(document_id)
      assert_equal target_account, restored_statement.account
      assert_equal "date,amount\n2026-07-01,12\n", restored_statement.original_file.download
      assert_equal restored_statement, restored_document.account_statement
      assert_equal "private notes", restored_document.file.download
      assert_equal "pending", restored_document.status

      again = Family::EvidenceArchive.new(@target).import_from(zipfile, user: @target_user, import_session: session)
      assert_equal 1, again[:statements_existing]
      assert_equal 1, again[:family_documents_existing]
    end
  end

  test "legacy vector document without a retained file is reported as unavailable" do
    document = @source.family_documents.create!(filename: "old-direct-upload.txt", status: "ready")

    Zip::File.open_buffer(Family::DataExporter.new(@source).generate_export) do |zipfile|
      manifest = JSON.parse(zipfile.read(Family::EvidenceArchive::MANIFEST_PATH))
      item = manifest.fetch("family_documents").find { |row| row.fetch("id") == document.id }
      assert_equal false, item.fetch("file_available")
      assert_nil zipfile.find_entry("evidence/family_documents/#{document.id}")

      result = Family::EvidenceArchive.new(@target).import_from(zipfile, user: @target_user)
      assert_includes result[:family_documents_unavailable], document.id
      assert_not @target.family_documents.exists?(id: document.id)
    end
  end

  test "legacy statement backed document recovers bytes from its original statement" do
    statement = AccountStatement.create_from_upload!(
      family: @source, account: accounts(:depository),
      file: uploaded_file(filename: "legacy.csv", content_type: "text/csv", content: "date,amount\n2026-07-02,8\n")
    )
    document = @source.family_documents.create!(
      filename: "legacy.csv", content_type: "text/csv", status: "ready", account_statement: statement
    )
    assert_not document.file.attached?

    Zip::File.open_buffer(Family::DataExporter.new(@source).generate_export) do |zipfile|
      manifest = JSON.parse(zipfile.read(Family::EvidenceArchive::MANIFEST_PATH))
      item = manifest.fetch("family_documents").find { |row| row.fetch("id") == document.id }
      assert_equal true, item.fetch("file_available")
      assert_equal "date,amount\n2026-07-02,8\n", zipfile.read("evidence/family_documents/#{document.id}")
    end
  end

  private

    def create_receipt(family, user, entity, transaction, bytes)
      receipt = family.receipts.new(
        user: user, financial_entity: entity, matched_transaction: transaction,
        name: "Test receipt", purchased_on: Date.new(2026, 7, 1), notes: "Synthetic purchase"
      )
      receipt.file.attach(io: StringIO.new(bytes), filename: "receipt.png", content_type: "image/png")
      receipt.save!
      receipt
    end
end
