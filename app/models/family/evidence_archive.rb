require "digest"
require "zip"

class Family::EvidenceArchive
  Error = Class.new(StandardError)

  MANIFEST_PATH = "evidence/manifest.json"
  RECEIPT_PATH = "evidence/receipts"
  TRANSACTION_ATTACHMENT_PATH = "evidence/transaction_attachments"
  MAX_MANIFEST_SIZE = 5.megabytes
  UUID = /\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/

  def initialize(family)
    @family = family
  end

  def write_to(zipfile)
    receipts = @family.receipts.with_attached_file.find_each.map do |receipt|
      raise Error, "Receipt #{receipt.id} has no file" unless receipt.file.attached?

      bytes = receipt.file.download
      raise Error, "Receipt #{receipt.id} has incomplete file data" unless bytes.bytesize == receipt.file.blob.byte_size

      zipfile.put_next_entry(receipt_path(receipt.id))
      zipfile.write(bytes)

      {
        id: receipt.id,
        user_id: receipt.user_id,
        financial_entity_id: receipt.financial_entity_id,
        transaction_id: receipt.transaction_id,
        name: receipt.name,
        purchased_on: receipt.purchased_on,
        notes: receipt.notes,
        created_at: receipt.created_at,
        updated_at: receipt.updated_at,
        filename: receipt.file.blob.filename.to_s,
        content_type: receipt.file.blob.content_type,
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

    manifest = {
      version: 2,
      source_family_id: @family.id,
      financial_entities: @family.financial_entities.order(:id).map { |entity| entity.as_json(only: %w[id name kind]) },
      account_assignments: @family.accounts.where.not(financial_entity_id: nil).order(:id).pluck(:id, :financial_entity_id).map do |account_id, entity_id|
        { account_id: account_id, financial_entity_id: entity_id }
      end,
      transaction_assignments: @family.transactions.where.not(financial_entity_id: nil).order(:id).pluck(:id, :financial_entity_id).map do |transaction_id, entity_id|
        { transaction_id: transaction_id, financial_entity_id: entity_id }
      end,
      receipts: receipts,
      transaction_attachments: transaction_attachments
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
    validate_transaction_attachment_files!(zipfile, manifest.fetch("transaction_attachments", []))

    summary = {
      entities_created: 0,
      receipts_created: 0,
      receipts_existing: 0,
      account_assignments_applied: 0,
      account_assignments_unresolved: 0,
      unresolved_account_ids: [],
      transaction_assignments_applied: 0,
      transaction_assignments_unresolved: 0,
      unresolved_transaction_ids: [],
      receipt_matches_unresolved: 0,
      receipts_with_unresolved_matches: [],
      receipt_uploaders_reassigned: 0
    }
    summary.merge!(transaction_attachments_created: 0, transaction_attachments_existing: 0,
                   transaction_attachments_unresolved: 0, unresolved_attachment_ids: [])

    ActiveRecord::Base.transaction do
      entity_map = import_entities(manifest.fetch("financial_entities"), summary)
      import_assignments(manifest.fetch("account_assignments"), :accounts, :account_id, entity_map, summary)
      import_assignments(manifest.fetch("transaction_assignments"), :transactions, :transaction_id, entity_map, summary)
      import_receipts(zipfile, manifest.fetch("receipts"), entity_map, user, summary)
      import_transaction_attachments(zipfile, manifest.fetch("transaction_attachments", []), summary)
    end

    summary
  end

  private

    def receipt_path(id)
      "#{RECEIPT_PATH}/#{id}"
    end

    def transaction_attachment_path(id)
      "#{TRANSACTION_ATTACHMENT_PATH}/#{id}"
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
      raise Error, "Unsupported evidence archive" unless manifest.is_a?(Hash) && [ 1, 2 ].include?(manifest["version"])
      validate_uuid!(manifest["source_family_id"])

      %w[financial_entities account_assignments transaction_assignments receipts].each do |key|
        raise Error, "Evidence manifest is missing #{key}" unless manifest[key].is_a?(Array)
      end
      if manifest["version"] == 2 && !manifest["transaction_attachments"].is_a?(Array)
        raise Error, "Evidence manifest is missing transaction_attachments"
      end

      entity_ids = manifest.fetch("financial_entities").map do |entity|
        validate_uuid!(entity["id"])
        raise Error, "Invalid financial entity" unless entity["name"].is_a?(String) && entity["name"].present? && FinancialEntity::KINDS.include?(entity["kind"])

        entity["id"]
      end
      raise Error, "Duplicate financial entity" unless entity_ids.uniq.size == entity_ids.size
      entity_names = manifest.fetch("financial_entities").map { |entity| entity.fetch("name") }
      raise Error, "Duplicate financial entity name" unless entity_names.uniq.size == entity_names.size

      { "account_assignments" => "account_id", "transaction_assignments" => "transaction_id" }.each do |key, id_key|
        manifest.fetch(key).each do |assignment|
          validate_uuid!(assignment[id_key])
          raise Error, "Unknown financial entity in assignment" unless entity_ids.include?(assignment["financial_entity_id"])
        end
      end

      receipt_ids = manifest.fetch("receipts").map do |receipt|
        validate_uuid!(receipt["id"])
        validate_uuid!(receipt["user_id"]) if receipt["user_id"].present?
        validate_uuid!(receipt["transaction_id"]) if receipt["transaction_id"].present?
        if receipt["financial_entity_id"].present? && !entity_ids.include?(receipt["financial_entity_id"])
          raise Error, "Unknown financial entity on receipt"
        end
        unless receipt["name"].is_a?(String) && receipt["name"].present? && receipt["filename"].is_a?(String) && receipt["filename"].present?
          raise Error, "Invalid receipt name or filename"
        end
        unless Receipt::ALLOWED_CONTENT_TYPES.include?(receipt["content_type"]) && receipt["byte_size"].is_a?(Integer) && receipt["byte_size"].between?(0, Receipt::MAX_FILE_SIZE)
          raise Error, "Invalid receipt file metadata"
        end
        raise Error, "Invalid receipt checksum" unless receipt["sha256"].to_s.match?(/\A[0-9a-f]{64}\z/)
        raise Error, "Invalid receipt notes" unless receipt["notes"].nil? || receipt["notes"].is_a?(String)

        Date.iso8601(receipt["purchased_on"]) if receipt["purchased_on"].present?
        Time.iso8601(receipt["created_at"])
        Time.iso8601(receipt["updated_at"])
        receipt["id"]
      end
      raise Error, "Duplicate receipt" unless receipt_ids.uniq.size == receipt_ids.size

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
    rescue Date::Error, ArgumentError, TypeError
      raise Error, "Invalid evidence date or timestamp"
    end

    def validate_uuid!(value)
      raise Error, "Invalid evidence identifier" unless value.is_a?(String) && value.match?(UUID)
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

    def import_receipts(zipfile, receipts, entity_map, fallback_user, summary)
      receipts.each do |data|
        existing = Receipt.find_by(id: data.fetch("id"))
        if existing
          unless existing.family_id == @family.id && existing.file.attached? && Digest::SHA256.hexdigest(existing.file.download) == data.fetch("sha256")
            raise Error, "Receipt identifier conflicts with target"
          end
          expected_entity_id = entity_map[data["financial_entity_id"]]&.id
          unless existing.name == data.fetch("name") && existing.purchased_on&.iso8601 == data["purchased_on"] &&
                 existing.notes == data["notes"] && existing.financial_entity_id == expected_entity_id
            raise Error, "Receipt metadata conflicts with target"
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
          matched_transaction: transaction,
          name: data.fetch("name"),
          purchased_on: data["purchased_on"],
          notes: data["notes"],
          created_at: data.fetch("created_at"),
          updated_at: data.fetch("updated_at")
        )
        receipt.file.attach(
          io: StringIO.new(zipfile.read(receipt_path(receipt.id))),
          filename: data.fetch("filename"),
          content_type: data.fetch("content_type")
        )
        receipt.save!
        summary[:receipts_created] += 1
      end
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

    def target_record(association, source_type, source_id)
      scope = @family.public_send(association)
      direct = scope.find_by(id: source_id)
      return direct if direct || !@import_session

      mapping = @import_session.source_mappings.find_by(source_type: source_type, source_id: source_id)
      scope.find_by(id: mapping.target_id) if mapping&.target_type == source_type
    end
end
