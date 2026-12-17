require "digest"
require "zip"

class Family::EvidenceArchive
  Error = Class.new(StandardError)

  MANIFEST_PATH = "evidence/manifest.json"
  RECEIPT_PATH = "evidence/receipts"
  TAX_DOCUMENT_PATH = "evidence/tax_documents"
  TRANSACTION_ATTACHMENT_PATH = "evidence/transaction_attachments"
  STATEMENT_PATH = "evidence/account_statements"
  FAMILY_DOCUMENT_PATH = "evidence/family_documents"
  MAX_MANIFEST_SIZE = 25.megabytes
  MAX_DOCUMENT_SIZE = 25.megabytes
  STATEMENT_ATTRIBUTES = %w[
    id filename content_type byte_size checksum content_sha256 source upload_status review_status
    currency period_start_on period_end_on opening_balance closing_balance parser_confidence
    match_confidence sanitized_parser_output institution_name_hint account_name_hint account_last4_hint
    created_at updated_at
  ].freeze
  UUID = /\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/

  def initialize(family)
    @family = family
  end

  def write_to(zipfile)
    receipts = @family.receipts.includes(:tags, :category).with_attached_file.find_each.map do |receipt|
      raise Error, "Receipt #{receipt.id} has no file" unless receipt.file.attached?

      bytes = receipt.file.download
      raise Error, "Receipt #{receipt.id} has incomplete file data" unless bytes.bytesize == receipt.file.blob.byte_size

      zipfile.put_next_entry(receipt_path(receipt.id))
      zipfile.write(bytes)

      {
        id: receipt.id,
        user_id: receipt.user_id,
        financial_entity_id: receipt.financial_entity_id,
        category_name: receipt.category&.name,
        tax_category_code: receipt.tax_category_code,
        property_account_id: receipt.property_account_id,
        transaction_id: receipt.transaction_id,
        name: receipt.name,
        purchased_on: receipt.purchased_on,
        recorded_amount: receipt.recorded_amount&.to_s("F"),
        amount_currency: receipt.amount_currency,
        gst_shown_amount_aud: receipt.gst_shown_amount_aud&.to_s("F"),
        supplier_abn: receipt.supplier_abn,
        source_key: receipt.source_key,
        deductible_use_percentage: receipt.deductible_use_percentage&.to_s("F"),
        tag_ids: receipt.tag_ids.sort,
        notes: receipt.notes,
        created_at: receipt.created_at,
        updated_at: receipt.updated_at,
        filename: receipt.file.blob.filename.to_s,
        content_type: receipt.file.blob.content_type,
        byte_size: bytes.bytesize,
        sha256: Digest::SHA256.hexdigest(bytes)
      }
    end

    tax_documents = @family.tax_documents.includes(:tags).with_attached_file.find_each.map do |document|
      raise Error, "Tax document #{document.id} has no file" unless document.file.attached?

      bytes = document.file.download
      raise Error, "Tax document #{document.id} has incomplete file data" unless bytes.bytesize == document.file.blob.byte_size

      zipfile.put_next_entry(tax_document_path(document.id))
      zipfile.write(bytes)

      {
        id: document.id,
        user_id: document.user_id,
        financial_entity_id: document.financial_entity_id,
        name: document.name,
        financial_year: document.financial_year,
        tax_category_code: document.tax_category_code,
        tag_ids: document.tag_ids.sort,
        document_on: document.document_on,
        notes: document.notes,
        created_at: document.created_at,
        updated_at: document.updated_at,
        filename: document.file.blob.filename.to_s,
        content_type: document.file.blob.content_type,
        byte_size: bytes.bytesize,
        sha256: Digest::SHA256.hexdigest(bytes)
      }
    end

    transaction_attachments = @family.transactions.with_attached_attachments.find_each.flat_map do |transaction|
      transaction.attachments.map do |attachment|
        bytes = attachment.download
        raise Error, "Transaction attachment #{attachment.id} has incomplete file data" unless bytes.bytesize == attachment.blob.byte_size

        zipfile.put_next_entry(transaction_attachment_path(attachment.id))
        zipfile.write(bytes)

        {
          id: attachment.id,
          transaction_id: transaction.id,
          filename: attachment.blob.filename.to_s,
          content_type: attachment.blob.content_type,
          byte_size: bytes.bytesize,
          sha256: Digest::SHA256.hexdigest(bytes)
        }
      end
    end

    statements = @family.account_statements.with_attached_original_file.find_each.map do |statement|
      raise Error, "Statement #{statement.id} has no original file" unless statement.original_file.attached?

      bytes = statement.original_file.download
      raise Error, "Statement #{statement.id} has incomplete file data" unless bytes.bytesize == statement.original_file.blob.byte_size

      zipfile.put_next_entry(statement_path(statement.id))
      zipfile.write(bytes)
      statement.attributes.slice(*STATEMENT_ATTRIBUTES).merge(
        "account_id" => statement.account_id,
        "suggested_account_id" => statement.suggested_account_id,
        "sha256" => Digest::SHA256.hexdigest(bytes)
      )
    end

    documents = @family.family_documents.includes(:account_statement).with_attached_file.find_each.map do |document|
      source_file = document.file if document.file.attached?
      source_file ||= document.account_statement&.original_file if document.account_statement&.original_file&.attached?
      row = document.attributes.slice("id", "filename", "content_type", "file_size", "metadata", "created_at", "updated_at")
        .merge("account_statement_id" => document.account_statement_id, "file_available" => source_file.present?)
      next row unless source_file

      bytes = source_file.download
      raise Error, "Family document #{document.id} has incomplete file data" unless bytes.bytesize == source_file.blob.byte_size

      zipfile.put_next_entry(family_document_path(document.id))
      zipfile.write(bytes)
      row.merge("byte_size" => bytes.bytesize, "sha256" => Digest::SHA256.hexdigest(bytes))
    end

    manifest = {
      version: 17,
      source_family_id: @family.id,
      financial_entities: @family.financial_entities.order(:id).map do |entity|
        entity.as_json(only: %w[id name kind sole_trader_tax_owner_id])
      end,
      tags: @family.tags.order(:id).map { |tag| tag.as_json(only: %w[id name color]) },
      account_assignments: @family.accounts.where.not(financial_entity_id: nil).order(:id).pluck(:id, :financial_entity_id).map do |account_id, entity_id|
        { account_id: account_id, financial_entity_id: entity_id }
      end,
      account_owner_assignments: @family.accounts.where.not(owner_financial_entity_id: nil).order(:id).pluck(:id, :owner_financial_entity_id).map do |account_id, entity_id|
        { account_id: account_id, financial_entity_id: entity_id }
      end,
      property_ownership_periods: @family.property_ownership_periods.order(:id).map do |period|
        period.as_json(only: %w[id property_account_id financial_entity_id share_bps start_on end_on source_ref created_at updated_at])
      end,
      transaction_assignments: @family.transactions.where.not(financial_entity_id: nil).order(:id).pluck(:id, :financial_entity_id).map do |transaction_id, entity_id|
        { transaction_id: transaction_id, financial_entity_id: entity_id }
      end,
      transaction_tax_categories: @family.transactions.where.not(tax_category_code: nil).order(:id).pluck(:id, :tax_category_code).map do |transaction_id, code|
        { transaction_id: transaction_id, tax_category_code: code }
      end,
      transaction_deductible_uses: @family.transactions.where.not(deductible_use_percentage: nil).order(:id)
        .pluck(:id, :deductible_use_percentage).map do |transaction_id, percentage|
          { transaction_id: transaction_id, deductible_use_percentage: percentage.to_s("F") }
        end,
      transaction_property_assignments: @family.transactions.where.not(property_account_id: nil).order(:id)
        .pluck(:id, :property_account_id).map do |transaction_id, property_account_id|
          { transaction_id: transaction_id, property_account_id: property_account_id }
        end,
      receipts: receipts,
      tax_documents: tax_documents,
      transaction_attachments: transaction_attachments,
      account_statements: statements,
      family_documents: documents
    }

    zipfile.put_next_entry(MANIFEST_PATH)
    zipfile.write(manifest.to_json)
  end

  def import_from(zipfile, user:, import_session: nil)
    raise Error, "Import user does not belong to the target family" unless user&.family_id == @family.id
    if import_session && (import_session.family_id != @family.id || !import_session.complete?)
      raise Error, "Import session must be complete and belong to the target family"
    end

    @import_session = import_session

    manifest = read_manifest(zipfile)
    validate_manifest!(manifest)
    validate_files!(zipfile, manifest.fetch("receipts"))
    validate_tax_document_files!(zipfile, manifest.fetch("tax_documents", []))
    validate_transaction_attachment_files!(zipfile, manifest.fetch("transaction_attachments", []))
    validate_statement_files!(zipfile, manifest.fetch("account_statements", []))
    validate_family_document_files!(zipfile, manifest.fetch("family_documents", []))

    summary = {
      entities_created: 0,
      tags_created: 0,
      tags_existing: 0,
      receipts_created: 0,
      receipts_existing: 0,
      account_assignments_applied: 0,
      account_assignments_unresolved: 0,
      unresolved_account_ids: [],
      transaction_assignments_applied: 0,
      transaction_assignments_unresolved: 0,
      unresolved_transaction_ids: [],
      transaction_tax_categories_applied: 0,
      transaction_tax_categories_unresolved: 0,
      transaction_deductible_uses_applied: 0,
      transaction_deductible_uses_unresolved: 0,
      transaction_properties_applied: 0,
      transaction_properties_unresolved: 0,
      receipt_matches_unresolved: 0,
      receipts_with_unresolved_matches: [],
      receipt_uploaders_reassigned: 0
    }
    summary.merge!(tax_documents_created: 0, tax_documents_existing: 0, tax_document_uploaders_reassigned: 0)
    summary.merge!(receipt_properties_unresolved: 0, receipts_with_unresolved_properties: [])
    summary.merge!(ownership_periods_created: 0, ownership_periods_existing: 0,
                   ownership_periods_unresolved: 0, unresolved_ownership_period_ids: [])
    summary.merge!(transaction_attachments_created: 0, transaction_attachments_existing: 0,
                   transaction_attachments_unresolved: 0, unresolved_attachment_ids: [])
    summary.merge!(account_owner_assignments_applied: 0, account_owner_assignments_unresolved: 0,
                   unresolved_account_owner_ids: [],
                   statements_created: 0, statements_existing: 0, statement_accounts_unresolved: [],
                   statement_suggested_accounts_unresolved: [],
                   family_documents_created: 0, family_documents_existing: 0,
                   family_documents_unavailable: [], family_document_statements_unresolved: [])

    ActiveRecord::Base.transaction do
      entity_map = import_entities(manifest.fetch("financial_entities"), summary)
      import_sole_trader_links(manifest.fetch("financial_entities"), entity_map) if manifest["version"] >= 12
      tag_map = import_tags(manifest.fetch("tags", []), summary)
      import_assignments(manifest.fetch("account_assignments"), :accounts, :account_id, entity_map, summary)
      import_owner_assignments(manifest.fetch("account_owner_assignments", []), entity_map, summary)
      import_property_ownership_periods(manifest.fetch("property_ownership_periods", []), entity_map, summary)
      import_assignments(manifest.fetch("transaction_assignments"), :transactions, :transaction_id, entity_map, summary)
      import_transaction_tax_categories(manifest.fetch("transaction_tax_categories", []), summary)
      import_transaction_deductible_uses(manifest.fetch("transaction_deductible_uses", []), summary)
      import_transaction_properties(manifest.fetch("transaction_property_assignments", []), summary)
      import_receipts(zipfile, manifest.fetch("receipts"), entity_map, tag_map, manifest.fetch("version"), user, summary)
      import_tax_documents(zipfile, manifest.fetch("tax_documents", []), entity_map, tag_map,
        manifest.fetch("version"), user, summary)
      import_transaction_attachments(zipfile, manifest.fetch("transaction_attachments", []), summary)
      statement_map = import_statements(zipfile, manifest.fetch("account_statements", []), summary)
      import_family_documents(zipfile, manifest.fetch("family_documents", []), statement_map, summary)
    end

    summary
  end

  private

    def receipt_path(id)
      "#{RECEIPT_PATH}/#{id}"
    end

    def tax_document_path(id)
      "#{TAX_DOCUMENT_PATH}/#{id}"
    end

    def transaction_attachment_path(id)
      "#{TRANSACTION_ATTACHMENT_PATH}/#{id}"
    end

    def statement_path(id)
      "#{STATEMENT_PATH}/#{id}"
    end

    def family_document_path(id)
      "#{FAMILY_DOCUMENT_PATH}/#{id}"
    end

    def read_manifest(zipfile)
      entry = zipfile.find_entry(MANIFEST_PATH)
      raise Error, "Evidence manifest is missing" unless entry
      raise Error, "Evidence manifest is too large" if entry.size > MAX_MANIFEST_SIZE

      JSON.parse(zipfile.read(MANIFEST_PATH))
    rescue JSON::ParserError
      raise Error, "Evidence manifest is not valid JSON"
    end

    def validate_manifest!(manifest)
      raise Error, "Unsupported evidence archive" unless manifest.is_a?(Hash) && (1..17).cover?(manifest["version"])
      validate_uuid!(manifest["source_family_id"])

      %w[financial_entities account_assignments transaction_assignments receipts].each do |key|
        raise Error, "Evidence manifest is missing #{key}" unless manifest[key].is_a?(Array)
      end
      if manifest["version"] >= 2 && !manifest["transaction_attachments"].is_a?(Array)
        raise Error, "Evidence manifest is missing transaction_attachments"
      end
      if manifest["version"] >= 3 && (!manifest["account_statements"].is_a?(Array) || !manifest["family_documents"].is_a?(Array))
        raise Error, "Evidence manifest is missing statement or document records"
      end
      if manifest["version"] >= 4 && !manifest["account_owner_assignments"].is_a?(Array)
        raise Error, "Evidence manifest is missing account_owner_assignments"
      end
      if manifest["version"] >= 6 && !manifest["tags"].is_a?(Array)
        raise Error, "Evidence manifest is missing tags"
      end
      if manifest["version"] >= 9 && !manifest["property_ownership_periods"].is_a?(Array)
        raise Error, "Evidence manifest is missing property ownership periods"
      end
      if manifest["version"] >= 10 && !manifest["transaction_tax_categories"].is_a?(Array)
        raise Error, "Evidence manifest is missing transaction tax categories"
      end
      if manifest["version"] >= 11 && !manifest["transaction_deductible_uses"].is_a?(Array)
        raise Error, "Evidence manifest is missing transaction deductible uses"
      end
      if manifest["version"] >= 13 && !manifest["tax_documents"].is_a?(Array)
        raise Error, "Evidence manifest is missing tax documents"
      end
      if manifest["version"] >= 15 && !manifest["transaction_property_assignments"].is_a?(Array)
        raise Error, "Evidence manifest is missing transaction property assignments"
      end

      entity_ids = manifest.fetch("financial_entities").map do |entity|
        validate_uuid!(entity["id"])
        raise Error, "Invalid financial entity" unless entity["name"].is_a?(String) && entity["name"].present? && FinancialEntity::KINDS.include?(entity["kind"])

        entity["id"]
      end
      raise Error, "Duplicate financial entity" unless entity_ids.uniq.size == entity_ids.size
      entity_names = manifest.fetch("financial_entities").map { |entity| entity.fetch("name") }
      raise Error, "Duplicate financial entity name" unless entity_names.uniq.size == entity_names.size
      if manifest["version"] >= 12
        entities_by_id = manifest.fetch("financial_entities").index_by { |entity| entity.fetch("id") }
        entities_by_id.each_value do |entity|
          raise Error, "Missing sole trader tax owner" unless entity.key?("sole_trader_tax_owner_id")

          owner_id = entity["sole_trader_tax_owner_id"]
          next if owner_id.nil?

          validate_uuid!(owner_id)
          unless entity["kind"] == "business" && entities_by_id[owner_id]&.fetch("kind") == "personal"
            raise Error, "Invalid sole trader tax owner"
          end
        end
      end

      tag_ids = manifest.fetch("tags", []).map do |tag|
        validate_uuid!(tag["id"])
        unless tag["name"].is_a?(String) && tag["name"].present? &&
               (tag["color"].nil? || (tag["color"].is_a?(String) && tag["color"].match?(/\A#[0-9a-fA-F]{6}\z/)))
          raise Error, "Invalid evidence tag"
        end

        tag["id"]
      end
      raise Error, "Duplicate evidence tag" unless tag_ids.uniq.size == tag_ids.size
      tag_names = manifest.fetch("tags", []).map { |tag| tag.fetch("name") }
      raise Error, "Duplicate evidence tag name" unless tag_names.uniq.size == tag_names.size

      { "account_assignments" => "account_id", "account_owner_assignments" => "account_id",
        "transaction_assignments" => "transaction_id" }.each do |key, id_key|
        manifest.fetch(key, []).each do |assignment|
          validate_uuid!(assignment[id_key])
          raise Error, "Unknown financial entity in assignment" unless entity_ids.include?(assignment["financial_entity_id"])
        end
      end
      manifest.fetch("transaction_tax_categories", []).each do |assignment|
        validate_uuid!(assignment["transaction_id"])
        raise Error, "Invalid transaction tax category" unless TaxCategory::CODES.include?(assignment["tax_category_code"])
      end
      deductible_transaction_ids = manifest.fetch("transaction_deductible_uses", []).map do |assignment|
        validate_uuid!(assignment["transaction_id"])
        value = assignment["deductible_use_percentage"]
        unless value.is_a?(String) && value.match?(/\A(?:100(?:\.0{1,2})?|\d{1,2}(?:\.\d{1,2})?)\z/)
          raise Error, "Invalid transaction deductible use"
        end
        assignment["transaction_id"]
      end
      raise Error, "Duplicate transaction deductible use" unless deductible_transaction_ids.uniq.size == deductible_transaction_ids.size

      property_transaction_ids = manifest.fetch("transaction_property_assignments", []).map do |assignment|
        validate_uuid!(assignment["transaction_id"])
        validate_uuid!(assignment["property_account_id"])
        assignment["transaction_id"]
      end
      raise Error, "Duplicate transaction property assignment" unless property_transaction_ids.uniq.size == property_transaction_ids.size

      ownership_period_ids = manifest.fetch("property_ownership_periods", []).map do |period|
        validate_uuid!(period["id"])
        validate_uuid!(period["property_account_id"])
        unless entity_ids.include?(period["financial_entity_id"]) &&
               period["share_bps"].is_a?(Integer) && period["share_bps"].between?(1, 10_000) &&
               (period["source_ref"].nil? || (period["source_ref"].is_a?(String) &&
                 period["source_ref"].length <= 500 && DatabaseTextValidator.acceptable?(period["source_ref"])))
          raise Error, "Invalid property ownership period"
        end
        start_on = Date.iso8601(period.fetch("start_on"))
        end_on = Date.iso8601(period["end_on"]) if period["end_on"].present?
        raise Error, "Invalid property ownership dates" if end_on && end_on < start_on
        Time.iso8601(period.fetch("created_at"))
        Time.iso8601(period.fetch("updated_at"))
        period["id"]
      end
      raise Error, "Duplicate property ownership period" unless ownership_period_ids.uniq.size == ownership_period_ids.size

      receipt_ids = manifest.fetch("receipts").map do |receipt|
        validate_uuid!(receipt["id"])
        validate_uuid!(receipt["user_id"]) if receipt["user_id"].present?
        validate_uuid!(receipt["transaction_id"]) if receipt["transaction_id"].present?
        if receipt["financial_entity_id"].present? && !entity_ids.include?(receipt["financial_entity_id"])
          raise Error, "Unknown financial entity on receipt"
        end
        if manifest["version"] >= 7 && (!receipt.key?("category_name") ||
            !(receipt["category_name"].nil? ||
              (receipt["category_name"].is_a?(String) && receipt["category_name"].length.between?(1, 255) &&
                DatabaseTextValidator.acceptable?(receipt["category_name"]))))
          raise Error, "Invalid receipt category"
        end
        if manifest["version"] >= 10 && (!receipt.key?("tax_category_code") ||
            !TaxCategory.valid?(receipt["tax_category_code"]))
          raise Error, "Invalid receipt tax category"
        end
        if manifest["version"] >= 8
          raise Error, "Missing receipt property" unless receipt.key?("property_account_id")
          validate_uuid!(receipt["property_account_id"]) if receipt["property_account_id"].present?
        end
        unless receipt["name"].is_a?(String) && receipt["name"].present? && receipt["filename"].is_a?(String) && receipt["filename"].present?
          raise Error, "Invalid receipt name or filename"
        end
        unless Receipt::ALLOWED_CONTENT_TYPES.include?(receipt["content_type"]) && receipt["byte_size"].is_a?(Integer) && receipt["byte_size"].between?(0, Receipt::MAX_FILE_SIZE)
          raise Error, "Invalid receipt file metadata"
        end
        raise Error, "Invalid receipt checksum" unless receipt["sha256"].to_s.match?(/\A[0-9a-f]{64}\z/)
        raise Error, "Invalid receipt notes" unless receipt["notes"].nil? || receipt["notes"].is_a?(String)
        validate_receipt_total!(receipt) if manifest["version"] >= 5
        validate_receipt_tax_evidence!(receipt, tag_ids) if manifest["version"] >= 6
        if manifest["version"] >= 16 && (!receipt.key?("supplier_abn") ||
            !(receipt["supplier_abn"].nil? || (receipt["supplier_abn"].is_a?(String) &&
              receipt["supplier_abn"].match?(/\A\d{11}\z/) && AustralianBusinessNumber.valid?(receipt["supplier_abn"]))))
          raise Error, "Invalid receipt supplier ABN"
        end
        if manifest["version"] >= 17 && (!receipt.key?("source_key") ||
            !(receipt["source_key"].nil? || (receipt["source_key"].is_a?(String) &&
              receipt["source_key"].match?(/\Agmail:[0-9a-f]{64}\z/))))
          raise Error, "Invalid receipt source"
        end

        Date.iso8601(receipt["purchased_on"]) if receipt["purchased_on"].present?
        Time.iso8601(receipt["created_at"])
        Time.iso8601(receipt["updated_at"])
        receipt["id"]
      end
      raise Error, "Duplicate receipt" unless receipt_ids.uniq.size == receipt_ids.size

      tax_document_ids = manifest.fetch("tax_documents", []).map do |document|
        validate_uuid!(document["id"])
        validate_uuid!(document["user_id"]) if document["user_id"].present?
        if document["financial_entity_id"].present? && !entity_ids.include?(document["financial_entity_id"])
          raise Error, "Unknown financial entity on tax document"
        end
        unless document["name"].is_a?(String) && document["name"].present? &&
               document["filename"].is_a?(String) && document["filename"].present? &&
               document["financial_year"].is_a?(Integer) && document["financial_year"].between?(1900, 2100) &&
               TaxCategory.valid?(document["tax_category_code"]) &&
               TaxDocument::ALLOWED_CONTENT_TYPES.include?(document["content_type"]) &&
               document["byte_size"].is_a?(Integer) && document["byte_size"].between?(1, TaxDocument::MAX_FILE_SIZE) &&
               document["sha256"].to_s.match?(/\A[0-9a-f]{64}\z/) &&
               (document["notes"].nil? || document["notes"].is_a?(String))
          raise Error, "Invalid tax document"
        end
        Date.iso8601(document["document_on"]) if document["document_on"].present?
        if manifest["version"] >= 14
          document_tags = document["tag_ids"]
          unless document_tags.is_a?(Array) && document_tags.all? { |id| id.is_a?(String) && tag_ids.include?(id) } &&
                 document_tags.uniq.size == document_tags.size
            raise Error, "Invalid tax document tags"
          end
        end
        Time.iso8601(document.fetch("created_at"))
        Time.iso8601(document.fetch("updated_at"))
        document["id"]
      end
      raise Error, "Duplicate tax document" unless tax_document_ids.uniq.size == tax_document_ids.size

      attachment_ids = manifest.fetch("transaction_attachments", []).map do |attachment|
        validate_uuid!(attachment["id"])
        validate_uuid!(attachment["transaction_id"])
        unless attachment["filename"].is_a?(String) && attachment["filename"].present? &&
               Transaction::ALLOWED_CONTENT_TYPES.include?(attachment["content_type"]) &&
               attachment["byte_size"].is_a?(Integer) && attachment["byte_size"].between?(0, Transaction::MAX_ATTACHMENT_SIZE) &&
               attachment["sha256"].to_s.match?(/\A[0-9a-f]{64}\z/)
          raise Error, "Invalid transaction attachment metadata"
        end

        attachment["id"]
      end
      raise Error, "Duplicate transaction attachment" unless attachment_ids.uniq.size == attachment_ids.size

      statement_ids = manifest.fetch("account_statements", []).map do |statement|
        validate_uuid!(statement["id"])
        validate_uuid!(statement["account_id"]) if statement["account_id"].present?
        validate_uuid!(statement["suggested_account_id"]) if statement["suggested_account_id"].present?
        unless statement["filename"].is_a?(String) && statement["filename"].present? &&
               AccountStatement::ALLOWED_CONTENT_TYPES.include?(statement["content_type"]) &&
               statement["byte_size"].is_a?(Integer) && statement["byte_size"].between?(1, AccountStatement::MAX_FILE_SIZE) &&
               statement["sha256"].to_s.match?(/\A[0-9a-f]{64}\z/)
          raise Error, "Invalid statement metadata"
        end
        statement["id"]
      end
      raise Error, "Duplicate statement" unless statement_ids.uniq.size == statement_ids.size

      document_ids = manifest.fetch("family_documents", []).map do |document|
        validate_uuid!(document["id"])
        validate_uuid!(document["account_statement_id"]) if document["account_statement_id"].present?
        raise Error, "Invalid family document" unless document["filename"].is_a?(String) && document["filename"].present? && [ true, false ].include?(document["file_available"])
        if document["file_available"]
          unless document["byte_size"].is_a?(Integer) && document["byte_size"].between?(1, MAX_DOCUMENT_SIZE) &&
                 document["sha256"].to_s.match?(/\A[0-9a-f]{64}\z/)
            raise Error, "Invalid family document file metadata"
          end
        end
        document["id"]
      end
      raise Error, "Duplicate family document" unless document_ids.uniq.size == document_ids.size
    rescue Date::Error, ArgumentError, TypeError
      raise Error, "Invalid evidence date or timestamp"
    end

    def validate_uuid!(value)
      raise Error, "Invalid evidence identifier" unless value.is_a?(String) && value.match?(UUID)
    end

    def validate_receipt_total!(receipt)
      amount = receipt["recorded_amount"]
      currency = receipt["amount_currency"]
      unless receipt.key?("recorded_amount") &&
             (amount.nil? || (amount.is_a?(String) && amount.match?(/\A(?:0|[1-9]\d{0,11})(?:\.\d{1,4})?\z/) && BigDecimal(amount).positive?))
        raise Error, "Invalid receipt total"
      end
      unless currency.is_a?(String) && Money::Currency.new(currency).iso_code == currency
        raise Error, "Invalid receipt currency"
      end
    rescue Money::Currency::UnknownCurrencyError, ArgumentError
      raise Error, "Invalid receipt currency"
    end

    def validate_receipt_tax_evidence!(receipt, tag_ids)
      gst = receipt["gst_shown_amount_aud"]
      percentage = receipt["deductible_use_percentage"]
      unless receipt.key?("gst_shown_amount_aud") &&
             (gst.nil? || (gst.is_a?(String) && gst.match?(/\A(?:0|[1-9]\d{0,11})(?:\.\d{1,4})?\z/)))
        raise Error, "Invalid printed GST amount"
      end
      unless receipt.key?("deductible_use_percentage") &&
             (percentage.nil? || (percentage.is_a?(String) && percentage.match?(/\A(?:0|[1-9]\d{0,2})(?:\.\d{1,2})?\z/) && BigDecimal(percentage) <= 100))
        raise Error, "Invalid deductible-use percentage"
      end
      if gst && receipt["amount_currency"] == "AUD" && receipt["recorded_amount"] && BigDecimal(gst) > BigDecimal(receipt["recorded_amount"])
        raise Error, "Printed GST exceeds receipt total"
      end
      receipt_tags = receipt["tag_ids"]
      unless receipt_tags.is_a?(Array) && receipt_tags.all? { |id| id.is_a?(String) && tag_ids.include?(id) } && receipt_tags.uniq.size == receipt_tags.size
        raise Error, "Invalid receipt tags"
      end
    end

    def validate_files!(zipfile, receipts)
      receipts.each do |receipt|
        entry = zipfile.find_entry(receipt_path(receipt.fetch("id")))
        raise Error, "Receipt file is missing" unless entry
        raise Error, "Receipt file is too large" if entry.size > Receipt::MAX_FILE_SIZE

        digest = Digest::SHA256.new
        size = 0
        entry.get_input_stream do |stream|
          while (chunk = stream.read(64.kilobytes))
            size += chunk.bytesize
            raise Error, "Receipt file is too large" if size > Receipt::MAX_FILE_SIZE
            digest.update(chunk)
          end
        end
        unless size == receipt.fetch("byte_size") && digest.hexdigest == receipt.fetch("sha256")
          raise Error, "Receipt file checksum mismatch"
        end
      end
    end

    def validate_tax_document_files!(zipfile, documents)
      documents.each do |document|
        validate_binary_file!(zipfile, tax_document_path(document.fetch("id")), document,
                              TaxDocument::MAX_FILE_SIZE, "Tax document")
      end
    end

    def validate_transaction_attachment_files!(zipfile, attachments)
      attachments.each do |attachment|
        entry = zipfile.find_entry(transaction_attachment_path(attachment.fetch("id")))
        raise Error, "Transaction attachment file is missing" unless entry
        raise Error, "Transaction attachment file is too large" if entry.size > Transaction::MAX_ATTACHMENT_SIZE

        digest = Digest::SHA256.new
        size = 0
        entry.get_input_stream do |stream|
          while (chunk = stream.read(64.kilobytes))
            size += chunk.bytesize
            raise Error, "Transaction attachment file is too large" if size > Transaction::MAX_ATTACHMENT_SIZE
            digest.update(chunk)
          end
        end
        unless size == attachment.fetch("byte_size") && digest.hexdigest == attachment.fetch("sha256")
          raise Error, "Transaction attachment file checksum mismatch"
        end
      end
    end

    def validate_statement_files!(zipfile, statements)
      statements.each do |statement|
        validate_binary_file!(zipfile, statement_path(statement.fetch("id")), statement,
                              AccountStatement::MAX_FILE_SIZE, "Statement")
      end
    end

    def validate_family_document_files!(zipfile, documents)
      documents.each do |document|
        next unless document.fetch("file_available")

        validate_binary_file!(zipfile, family_document_path(document.fetch("id")), document,
                              MAX_DOCUMENT_SIZE, "Family document")
      end
    end

    def validate_binary_file!(zipfile, path, data, max_size, label)
      entry = zipfile.find_entry(path)
      raise Error, "#{label} file is missing" unless entry
      raise Error, "#{label} file is too large" if entry.size > max_size

      digest = Digest::SHA256.new
      size = 0
      entry.get_input_stream do |stream|
        while (chunk = stream.read(64.kilobytes))
          size += chunk.bytesize
          raise Error, "#{label} file is too large" if size > max_size
          digest.update(chunk)
        end
      end
      raise Error, "#{label} file checksum mismatch" unless size == data.fetch("byte_size") && digest.hexdigest == data.fetch("sha256")
    end

    def import_entities(entities, summary)
      entities.to_h do |data|
        entity = @family.financial_entities.find_by(name: data.fetch("name"))
        if entity
          raise Error, "Financial entity kind conflicts with target" unless entity.kind == data.fetch("kind")
        else
          entity = @family.financial_entities.create!(name: data.fetch("name"), kind: data.fetch("kind"))
          summary[:entities_created] += 1
        end
        [ data.fetch("id"), entity ]
      end
    end

    def import_sole_trader_links(entities, entity_map)
      entities.each do |data|
        owner_id = data.fetch("sole_trader_tax_owner_id")
        next unless owner_id

        business = entity_map.fetch(data.fetch("id"))
        owner = entity_map.fetch(owner_id)
        if business.sole_trader_tax_owner_id.present? && business.sole_trader_tax_owner_id != owner.id
          raise Error, "Sole trader tax owner conflicts with target"
        end

        business.update!(sole_trader_tax_owner: owner) if business.sole_trader_tax_owner_id.nil?
      end
    end

    def import_tags(tags, summary)
      tags.to_h do |data|
        tag = @family.tags.find_by(name: data.fetch("name"))
        if tag
          summary[:tags_existing] += 1
        else
          tag = @family.tags.create!(name: data.fetch("name"), color: data.fetch("color"))
          summary[:tags_created] += 1
        end
        [ data.fetch("id"), tag ]
      end
    end

    def import_assignments(assignments, association, id_key, entity_map, summary)
      applied_key = association == :accounts ? :account_assignments_applied : :transaction_assignments_applied
      unresolved_key = association == :accounts ? :account_assignments_unresolved : :transaction_assignments_unresolved
      unresolved_ids_key = association == :accounts ? :unresolved_account_ids : :unresolved_transaction_ids
      assignments.each do |data|
        source_type = association == :accounts ? "Account" : "Transaction"
        record = target_record(association, source_type, data.fetch(id_key.to_s))
        unless record
          summary[unresolved_key] += 1
          summary[unresolved_ids_key] << data.fetch(id_key.to_s)
          next
        end

        entity = entity_map.fetch(data.fetch("financial_entity_id"))
        raise Error, "Financial entity assignment conflicts with target" if record.financial_entity_id.present? && record.financial_entity_id != entity.id

        if record.financial_entity_id.nil?
          record.update!(financial_entity: entity)
          summary[applied_key] += 1
        end
      end
    end

    def import_transaction_tax_categories(assignments, summary)
      assignments.each do |data|
        transaction = target_record(:transactions, "Transaction", data.fetch("transaction_id"))
        unless transaction
          summary[:transaction_tax_categories_unresolved] += 1
          next
        end

        code = data.fetch("tax_category_code")
        if transaction.tax_category_code.present? && transaction.tax_category_code != code
          raise Error, "Transaction tax category conflicts with target"
        end
        if transaction.tax_category_code.nil?
          transaction.update!(tax_category_code: code)
          summary[:transaction_tax_categories_applied] += 1
        end
      end
    end

    def import_transaction_deductible_uses(assignments, summary)
      assignments.each do |data|
        transaction = target_record(:transactions, "Transaction", data.fetch("transaction_id"))
        unless transaction
          summary[:transaction_deductible_uses_unresolved] += 1
          next
        end

        percentage = BigDecimal(data.fetch("deductible_use_percentage"))
        if transaction.deductible_use_percentage && transaction.deductible_use_percentage != percentage
          raise Error, "Transaction deductible use conflicts with target"
        end
        if transaction.deductible_use_percentage.nil?
          transaction.update!(deductible_use_percentage: percentage)
          summary[:transaction_deductible_uses_applied] += 1
        end
      end
    end

    def import_transaction_properties(assignments, summary)
      assignments.each do |data|
        transaction = target_record(:transactions, "Transaction", data.fetch("transaction_id"))
        property = target_record(:accounts, "Account", data.fetch("property_account_id"))
        unless transaction && property
          summary[:transaction_properties_unresolved] += 1
          next
        end

        if transaction.property_account_id.present? && transaction.property_account_id != property.id
          raise Error, "Transaction property assignment conflicts with target"
        end
        if transaction.property_account_id.nil?
          transaction.update!(property_account: property)
          summary[:transaction_properties_applied] += 1
        end
      end
    end

    def import_owner_assignments(assignments, entity_map, summary)
      assignments.each do |data|
        account = target_record(:accounts, "Account", data.fetch("account_id"))
        unless account
          summary[:account_owner_assignments_unresolved] += 1
          summary[:unresolved_account_owner_ids] << data.fetch("account_id")
          next
        end

        entity = entity_map.fetch(data.fetch("financial_entity_id"))
        if account.owner_financial_entity_id.present? && account.owner_financial_entity_id != entity.id
          raise Error, "Account owner assignment conflicts with target"
        end

        if account.owner_financial_entity_id.nil?
          account.update!(owner_financial_entity: entity)
          summary[:account_owner_assignments_applied] += 1
        end
      end
    end

    def import_receipts(zipfile, receipts, entity_map, tag_map, version, fallback_user, summary)
      categories_by_name = {}
      receipts.each do |data|
        category = if version >= 7 && data["category_name"].present?
          categories_by_name[data["category_name"]] ||= @family.categories.find_or_create_by!(name: data["category_name"])
        end
        property = target_record(:accounts, "Account", data["property_account_id"]) if version >= 8 && data["property_account_id"].present?
        raise Error, "Receipt property is not a property account" if property && property.accountable_type != "Property"
        if version >= 8 && data["property_account_id"].present? && !property
          summary[:receipt_properties_unresolved] += 1
          summary[:receipts_with_unresolved_properties] << data.fetch("id")
        end
        existing = Receipt.find_by(id: data.fetch("id"))
        if existing
          unless existing.family_id == @family.id && existing.file.attached? && Digest::SHA256.hexdigest(existing.file.download) == data.fetch("sha256")
            raise Error, "Receipt identifier conflicts with target"
          end
          expected_entity_id = entity_map[data["financial_entity_id"]]&.id
          expected_amount = BigDecimal(data["recorded_amount"]) if data["recorded_amount"].present?
          unless existing.name == data.fetch("name") && existing.purchased_on&.iso8601 == data["purchased_on"] &&
                 existing.notes == data["notes"] && existing.financial_entity_id == expected_entity_id &&
                 existing.recorded_amount == expected_amount && existing.amount_currency == data.fetch("amount_currency", "AUD")
            raise Error, "Receipt metadata conflicts with target"
          end
          if version >= 6
            expected_tags = data.fetch("tag_ids").map { |id| tag_map.fetch(id).id }.sort
            unless existing.gst_shown_amount_aud == (BigDecimal(data["gst_shown_amount_aud"]) if data["gst_shown_amount_aud"].present?) &&
                   existing.deductible_use_percentage == (BigDecimal(data["deductible_use_percentage"]) if data["deductible_use_percentage"].present?) &&
                   existing.tag_ids.sort == expected_tags
              raise Error, "Receipt tax evidence or tags conflict with target"
            end
          end
          if version >= 10 && existing.tax_category_code != data["tax_category_code"]
            raise Error, "Receipt tax category conflicts with target"
          end
          if version >= 16 && existing.supplier_abn != data["supplier_abn"]
            raise Error, "Receipt supplier ABN conflicts with target"
          end
          if version >= 17 && existing.source_key != data["source_key"]
            raise Error, "Receipt source conflicts with target"
          end
          if version >= 7 && category
            raise Error, "Receipt category conflicts with target" if existing.category_id && existing.category_id != category.id
            existing.update!(category: category) if existing.category_id.nil?
          end
          if version >= 8 && property
            raise Error, "Receipt property conflicts with target" if existing.property_account_id && existing.property_account_id != property.id
            existing.update!(property_account: property) if existing.property_account_id.nil?
          end
          if data["transaction_id"].present?
            expected_transaction = target_record(:transactions, "Transaction", data["transaction_id"])
            if expected_transaction
              raise Error, "Receipt match conflicts with target" unless existing.transaction_id == expected_transaction.id
            else
              summary[:receipt_matches_unresolved] += 1
              summary[:receipts_with_unresolved_matches] << data.fetch("id")
            end
          end
          summary[:receipts_existing] += 1
          next
        end

        original_user = @family.users.find_by(id: data["user_id"]) if data["user_id"].present?
        summary[:receipt_uploaders_reassigned] += 1 if data["user_id"].present? && !original_user
        transaction = target_record(:transactions, "Transaction", data["transaction_id"]) if data["transaction_id"].present?
        summary[:receipt_matches_unresolved] += 1 if data["transaction_id"].present? && !transaction
        summary[:receipts_with_unresolved_matches] << data.fetch("id") if data["transaction_id"].present? && !transaction

        receipt = @family.receipts.new(
          id: data.fetch("id"),
          user: original_user || fallback_user,
          financial_entity: entity_map[data["financial_entity_id"]],
          category: category,
          tax_category_code: data["tax_category_code"],
          property_account: property,
          matched_transaction: transaction,
          name: data.fetch("name"),
          purchased_on: data["purchased_on"],
          recorded_amount: data["recorded_amount"],
          amount_currency: data.fetch("amount_currency", "AUD"),
          gst_shown_amount_aud: data["gst_shown_amount_aud"],
          supplier_abn: data["supplier_abn"],
          source_key: data["source_key"],
          deductible_use_percentage: data["deductible_use_percentage"],
          notes: data["notes"],
          created_at: data.fetch("created_at"),
          updated_at: data.fetch("updated_at")
        )
        receipt.file.attach(
          io: StringIO.new(zipfile.read(receipt_path(receipt.id))),
          filename: data.fetch("filename"),
          content_type: data.fetch("content_type")
        )
        receipt.tags = data.fetch("tag_ids", []).map { |id| tag_map.fetch(id) }
        receipt.save!
        summary[:receipts_created] += 1
      end

      return if version >= 11

      receipts.group_by { |data| data["transaction_id"] }.each do |source_transaction_id, rows|
        next if source_transaction_id.blank?

        percentages = rows.filter_map { |data| BigDecimal(data["deductible_use_percentage"]) if data["deductible_use_percentage"].present? }.uniq
        next unless percentages.one?

        transaction = target_record(:transactions, "Transaction", source_transaction_id)
        transaction.update!(deductible_use_percentage: percentages.first) if transaction && transaction.deductible_use_percentage.nil?
      end
    end

    def import_property_ownership_periods(periods, entity_map, summary)
      periods.each do |data|
        property = target_record(:accounts, "Account", data.fetch("property_account_id"))
        unless property
          summary[:ownership_periods_unresolved] += 1
          summary[:unresolved_ownership_period_ids] << data.fetch("id")
          next
        end
        raise Error, "Ownership account is not a property" unless property.accountable_type == "Property"

        entity = entity_map.fetch(data.fetch("financial_entity_id"))
        existing = PropertyOwnershipPeriod.find_by(id: data.fetch("id"))
        if existing
          unless existing.family_id == @family.id && existing.property_account_id == property.id &&
                 existing.financial_entity_id == entity.id && existing.share_bps == data.fetch("share_bps") &&
                 existing.start_on.iso8601 == data.fetch("start_on") &&
                 existing.end_on&.iso8601 == data["end_on"] && existing.source_ref == data["source_ref"]
            raise Error, "Property ownership identifier conflicts with target"
          end
          summary[:ownership_periods_existing] += 1
          next
        end

        period = @family.property_ownership_periods.new(
          id: data.fetch("id"), property_account: property, financial_entity: entity,
          share_bps: data.fetch("share_bps"), start_on: data.fetch("start_on"), end_on: data["end_on"],
          source_ref: data["source_ref"], created_at: data.fetch("created_at"), updated_at: data.fetch("updated_at")
        )
        period.save_with_account_lock!
        summary[:ownership_periods_created] += 1
      end
    rescue ActiveRecord::RecordInvalid
      raise Error, "Invalid property ownership data"
    end

    def import_transaction_attachments(zipfile, attachments, summary)
      attachments.each do |data|
        transaction = target_record(:transactions, "Transaction", data.fetch("transaction_id"))
        unless transaction
          summary[:transaction_attachments_unresolved] += 1
          summary[:unresolved_attachment_ids] << data.fetch("id")
          next
        end

        existing = transaction.attachments.find do |attachment|
          attachment.blob.custom_metadata["sure_source_attachment_id"] == data.fetch("id")
        end
        if existing
          unless existing.blob.filename.to_s == data.fetch("filename") &&
                 existing.blob.content_type == data.fetch("content_type") &&
                 Digest::SHA256.hexdigest(existing.download) == data.fetch("sha256")
            raise Error, "Transaction attachment conflicts with target"
          end
          summary[:transaction_attachments_existing] += 1
          next
        end

        blob = ActiveStorage::Blob.create_and_upload!(
          io: StringIO.new(zipfile.read(transaction_attachment_path(data.fetch("id")))),
          filename: data.fetch("filename"), content_type: data.fetch("content_type")
        )
        blob.custom_metadata = { "sure_source_attachment_id" => data.fetch("id") }
        blob.save!
        transaction.attachments.attach(blob)
        summary[:transaction_attachments_created] += 1
      end
    end

    def import_statements(zipfile, statements, summary)
      statements.to_h do |data|
        source_id = data.fetch("id")
        account = target_record(:accounts, "Account", data["account_id"]) if data["account_id"].present?
        suggested_account = target_record(:accounts, "Account", data["suggested_account_id"]) if data["suggested_account_id"].present?
        summary[:statement_accounts_unresolved] << source_id if data["account_id"].present? && !account
        if data["suggested_account_id"].present? && !suggested_account
          summary[:statement_suggested_accounts_unresolved] << source_id
        end
        existing = AccountStatement.find_by(id: source_id)
        if existing
          unless existing.family_id == @family.id && existing.original_file.attached? &&
                 existing.filename == data.fetch("filename") &&
                 Digest::SHA256.hexdigest(existing.original_file.download) == data.fetch("sha256") &&
                 existing.account_id == account&.id && existing.suggested_account_id == suggested_account&.id
            raise Error, "Statement identifier conflicts with target"
          end
          summary[:statements_existing] += 1
          next [ source_id, existing ]
        end

        statement = @family.account_statements.new(data.slice(*STATEMENT_ATTRIBUTES))
        statement.account = account
        statement.suggested_account = suggested_account
        statement.original_file.attach(
          io: StringIO.new(zipfile.read(statement_path(source_id))),
          filename: data.fetch("filename"), content_type: data.fetch("content_type")
        )
        statement.save!
        summary[:statements_created] += 1
        [ source_id, statement ]
      end
    end

    def import_tax_documents(zipfile, documents, entity_map, tag_map, version, fallback_user, summary)
      documents.each do |data|
        source_id = data.fetch("id")
        entity = entity_map[data["financial_entity_id"]]
        existing = TaxDocument.find_by(id: source_id)
        if existing
          expected_tags = data.fetch("tag_ids", []).map { |id| tag_map.fetch(id).id }.sort if version >= 14
          unless existing.family_id == @family.id && existing.file.attached? &&
                 Digest::SHA256.hexdigest(existing.file.download) == data.fetch("sha256") &&
                 existing.name == data.fetch("name") && existing.financial_year == data.fetch("financial_year") &&
                 existing.financial_entity_id == entity&.id && existing.tax_category_code == data["tax_category_code"] &&
                 existing.document_on&.iso8601 == data["document_on"] && existing.notes == data["notes"] &&
                 (version < 14 || existing.tag_ids.sort == expected_tags)
            raise Error, "Tax document identifier conflicts with target"
          end
          summary[:tax_documents_existing] += 1
          next
        end

        original_user = @family.users.find_by(id: data["user_id"]) if data["user_id"].present?
        summary[:tax_document_uploaders_reassigned] += 1 if data["user_id"].present? && !original_user
        document = @family.tax_documents.new(
          id: source_id, user: original_user || fallback_user, financial_entity: entity,
          name: data.fetch("name"), financial_year: data.fetch("financial_year"),
          tax_category_code: data["tax_category_code"], document_on: data["document_on"],
          notes: data["notes"], created_at: data.fetch("created_at"), updated_at: data.fetch("updated_at")
        )
        document.file.attach(
          io: StringIO.new(zipfile.read(tax_document_path(source_id))),
          filename: data.fetch("filename"), content_type: data.fetch("content_type")
        )
        document.tags = data.fetch("tag_ids", []).map { |id| tag_map.fetch(id) }
        document.save!
        summary[:tax_documents_created] += 1
      end
    end

    def import_family_documents(zipfile, documents, statement_map, summary)
      documents.each do |data|
        source_id = data.fetch("id")
        unless data.fetch("file_available")
          summary[:family_documents_unavailable] << source_id
          next
        end

        statement = statement_map[data["account_statement_id"]] if data["account_statement_id"].present?
        if data["account_statement_id"].present? && !statement
          summary[:family_document_statements_unresolved] << source_id
        end
        existing = FamilyDocument.find_by(id: source_id)
        if existing
          unless existing.family_id == @family.id && existing.file.attached? &&
                 existing.filename == data.fetch("filename") &&
                 Digest::SHA256.hexdigest(existing.file.download) == data.fetch("sha256") &&
                 existing.account_statement_id == statement&.id
            raise Error, "Family document identifier conflicts with target"
          end
          summary[:family_documents_existing] += 1
          next
        end

        document = @family.family_documents.new(
          id: source_id, filename: data.fetch("filename"), content_type: data["content_type"],
          file_size: data.fetch("byte_size"), metadata: data["metadata"] || {},
          account_statement: statement, status: "pending", created_at: data["created_at"], updated_at: data["updated_at"]
        )
        document.file.attach(
          io: StringIO.new(zipfile.read(family_document_path(source_id))),
          filename: data.fetch("filename"), content_type: data["content_type"]
        )
        document.save!
        summary[:family_documents_created] += 1
      end
    end

    def target_record(association, source_type, source_id)
      scope = @family.public_send(association)
      direct = scope.find_by(id: source_id)
      return direct if direct || !@import_session

      mapping = @import_session.source_mappings.find_by(source_type: source_type, source_id: source_id)
      scope.find_by(id: mapping.target_id) if mapping&.target_type == source_type
    end
end
