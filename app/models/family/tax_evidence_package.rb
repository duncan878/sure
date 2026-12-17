require "csv"
require "digest"
require "zip"

class Family::TaxEvidencePackage
  TooLarge = Class.new(StandardError)
  IncompleteEvidence = Class.new(StandardError)

  MAX_EVIDENCE_BYTES = 250.megabytes
  EXTENSIONS = {
    "application/pdf" => ".pdf",
    "image/jpeg" => ".jpg",
    "image/jpg" => ".jpg",
    "image/png" => ".png",
    "image/gif" => ".gif",
    "image/webp" => ".webp"
  }.freeze

  attr_reader :report, :code

  def initialize(report:, code: nil)
    raise ArgumentError, "Invalid tax evidence category" if
      code.present? && code != "unclassified" && !TaxCategory.valid?(code)

    @report = report
    @code = code
  end

  def generate
    business_reports = linked_business_reports
    included_reports = [ report ] + business_reports
    property_report = Family::PropertyEvidenceReport.new(family: report.family, user: report.user,
      start_year: report.start_year, entity: report.entity, code:, tag: report.tag)
    property_records = property_report.visible_records
    property_transaction_records = property_report.visible_transaction_records
    transaction_ids = included_reports.flat_map { |source| source.filtered_transactions(code).pluck(:id) } |
      property_transaction_records.map { |record| record.transaction.id }
    transactions = report.family.transactions.where(id: transaction_ids)
      .includes(:category, :tags, entry: { account: [ :financial_entity, :owner_financial_entity ] })
      .with_attached_attachments.to_a
    unmatched_receipts = included_reports.flat_map do |source|
      source.filtered_unmatched_receipts(code).includes(:tags, :category, :property_account,
        matched_transaction: { entry: :account }).to_a
    end.uniq(&:id)
    matched_receipts = report.family.receipts.visible_to(report.user)
      .where(transaction_id: transactions.map(&:id))
      .includes(:tags, :category, :property_account, :financial_entity,
        matched_transaction: { entry: { account: [ :financial_entity, :owner_financial_entity ] } },
        file_attachment: :blob).to_a
    receipts = (unmatched_receipts + matched_receipts + property_records.map(&:receipt))
      .uniq(&:id).sort_by { |receipt| [ receipt.financial_year_date, receipt.id ] }
    documents = included_reports.flat_map do |source|
      selected_documents(source).includes(:tags, :financial_entity, file_attachment: :blob).order(:id).to_a
    end.uniq(&:id).sort_by(&:id)
    attachments = transactions.flat_map do |transaction|
      transaction.attachments.map { |attachment| [ transaction, attachment ] }
    end

    check_evidence_size!(receipts, documents, attachments)

    Zip::OutputStream.write_buffer do |zipfile|
      add_text(zipfile, "README.txt", I18n.t("sure_family.tax_evidence.package_readme",
        start: report.start_year, finish: report.start_year + 1) +
        (business_reports.any? ? I18n.t("sure_family.tax_evidence.package_linked_businesses_readme") : ""))

      receipt_files = receipts.to_h do |receipt|
        [ receipt.id, add_file(zipfile, "receipts", receipt.id, receipt.file) ]
      end
      document_files = documents.to_h do |document|
        [ document.id, add_file(zipfile, "tax_documents", document.id, document.file) ]
      end
      attachment_files = attachments.to_h do |_transaction, attachment|
        [ attachment.id, add_file(zipfile, "transaction_attachments", attachment.id, attachment) ]
      end

      add_text(zipfile, "transactions.csv", transactions_csv(transactions, receipts, receipt_files, attachment_files))
      add_text(zipfile, "receipts.csv", receipts_csv(receipts, receipt_files))
      add_text(zipfile, "tax_documents.csv", documents_csv(documents, document_files))
      add_text(zipfile, "transaction_attachments.csv", attachments_csv(attachments, attachment_files))
      add_text(zipfile, "property_ownership.csv",
        property_csv(property_records, property_transaction_records, receipt_files, attachment_files))
      add_text(zipfile, "linked_sole_trader_businesses.csv", linked_businesses_csv(business_reports)) if business_reports.any?
    end
  end

  private

    def linked_business_reports
      return [] unless report.entity&.kind == "personal" && code.blank? && report.tag.nil?

      report.entity.sole_trader_businesses.order(:name).map do |business|
        Family::TaxEvidenceReport.new(family: report.family, user: report.user,
          start_year: report.start_year, entity: business)
      end
    end

    def linked_businesses_csv(business_reports)
      csv(%w[individual_entity_id individual_entity_name business_entity_id business_entity_name]) do |write|
        business_reports.each do |business_report|
          write.call([ report.entity.id, report.entity.name, business_report.entity.id, business_report.entity.name ])
        end
      end
    end

    def selected_documents(source_report)
      scope = source_report.documents
      return scope unless code.present?

      scope.where(tax_category_code: code == "unclassified" ? nil : code)
    end

    def check_evidence_size!(receipts, documents, attachments)
      files = receipts.map(&:file) + documents.map(&:file)
      raise IncompleteEvidence, "An original file is missing" if files.any? { |file| !file.attached? }

      blobs = files.map(&:blob) + attachments.map { |_transaction, attachment| attachment.blob }
      raise IncompleteEvidence, "An original file is missing" if blobs.any?(&:nil?)
      raise TooLarge if blobs.sum(&:byte_size) > MAX_EVIDENCE_BYTES
    end

    def add_file(zipfile, kind, id, file)
      blob = file.blob
      bytes = file.download
      raise IncompleteEvidence, "An original file is incomplete" unless bytes.bytesize == blob.byte_size

      path = "evidence/#{kind}/#{id}#{EXTENSIONS.fetch(blob.content_type, '.bin')}"
      zipfile.put_next_entry(path)
      zipfile.write(bytes)
      { path:, filename: blob.filename.to_s, sha256: Digest::SHA256.hexdigest(bytes), byte_size: bytes.bytesize }
    end

    def add_text(zipfile, path, value)
      zipfile.put_next_entry(path)
      zipfile.write(value)
    end

    def csv(headers)
      CSV.generate(force_quotes: true) do |writer|
        writer << CsvSanitizer.sanitize_row(headers)
        yield ->(row) { writer << CsvSanitizer.sanitize_row(row) }
      end
    end

    def transactions_csv(transactions, receipts, receipt_files, attachment_files)
      receipts_by_transaction = receipts.select(&:transaction_id).group_by(&:transaction_id)
      csv(%w[transaction_id date payment_account payment_account_owner_entity activity_entity amount currency
             name category tax_category_code tax_category_label estimated_deductible_use_percent tags notes
             receipt_ids evidence_paths]) do |write|
        transactions.each do |transaction|
          entry = transaction.entry
          account = entry.account
          receipt_rows = receipts_by_transaction.fetch(transaction.id, [])
          paths = receipt_rows.map { |receipt| receipt_files.fetch(receipt.id).fetch(:path) } +
            transaction.attachments.map { |attachment| attachment_files.fetch(attachment.id).fetch(:path) }
          write.call([ transaction.id, entry.date&.iso8601, account.name,
            account.owner_financial_entity&.name, transaction.effective_financial_entity&.name,
            entry.amount.to_s, entry.currency, entry.name, transaction.category&.name,
            transaction.tax_category_code, TaxCategory.label(transaction.tax_category_code),
            transaction.deductible_use_percentage&.to_s("F"), transaction.tags.map(&:name).sort.join("; "),
            entry.notes, receipt_rows.map(&:id).join("; "), paths.join("; ") ])
        end
      end
    end

    def receipts_csv(receipts, files)
      csv(%w[receipt_id linked_transaction_id purchased_on suggested_purchased_on activity_entity
             payment_account payment_account_owner_entity name category tax_category_code tax_category_label
             recorded_total currency gst_printed_aud supplier_abn estimated_deductible_use_percent property
             tags notes filename byte_size sha256 evidence_path]) do |write|
        receipts.each do |receipt|
          transaction = receipt.matched_transaction
          account = transaction&.entry&.account
          file = files.fetch(receipt.id)
          write.call([ receipt.id, receipt.transaction_id, receipt.purchased_on&.iso8601,
            receipt.suggested_purchased_on&.iso8601, receipt.activity_financial_entity&.name,
            account&.name, account&.owner_financial_entity&.name, receipt.name,
            receipt.activity_category&.name, receipt.activity_tax_category_code,
            TaxCategory.label(receipt.activity_tax_category_code), receipt.recorded_amount&.to_s("F"),
            receipt.amount_currency, receipt.gst_shown_amount_aud&.to_s("F"), receipt.supplier_abn,
            receipt.activity_deductible_use_percentage&.to_s("F"), receipt.property_account&.name,
            receipt.tags.map(&:name).sort.join("; "), receipt.notes, file.fetch(:filename),
            file.fetch(:byte_size), file.fetch(:sha256), file.fetch(:path) ])
        end
      end
    end

    def documents_csv(documents, files)
      csv(%w[document_id financial_year_start document_on entity name tax_category_code tax_category_label
             tags notes filename byte_size sha256 evidence_path]) do |write|
        documents.each do |document|
          file = files.fetch(document.id)
          write.call([ document.id, document.financial_year, document.document_on&.iso8601,
            document.financial_entity&.name, document.name, document.tax_category_code,
            TaxCategory.label(document.tax_category_code), document.tags.map(&:name).sort.join("; "),
            document.notes, file.fetch(:filename), file.fetch(:byte_size), file.fetch(:sha256), file.fetch(:path) ])
        end
      end
    end

    def attachments_csv(attachments, files)
      csv(%w[attachment_id transaction_id filename byte_size sha256 evidence_path]) do |write|
        attachments.each do |transaction, attachment|
          file = files.fetch(attachment.id)
          write.call([ attachment.id, transaction.id, file.fetch(:filename), file.fetch(:byte_size),
            file.fetch(:sha256), file.fetch(:path) ])
        end
      end
    end

    def property_csv(records, transaction_records, receipt_files, attachment_files)
      csv(%w[receipt_id property status owner_entity ownership_period_id ownership_start_on
             ownership_end_on ownership_source_ref ownership_percent owner_gross_aud
             estimated_deductible_use_percent owner_recorded_use_aud linked_transaction_id evidence_path]) do |write|
        records.each do |record|
          receipt = record.receipt
          shares = record.split.shares
          shares = [ nil ] if shares.empty?
          shares.each do |share|
            next if share && report.entity && share.entity.id != report.entity.id

            write.call([ receipt.id, receipt.property_account.name, record.status,
              share&.entity&.name, share&.period&.id, share&.period&.start_on&.iso8601,
              share&.period&.end_on&.iso8601, share&.period&.source_ref, share&.share_percent&.to_s("F"),
              share&.gross_amount_aud&.to_s("F"), receipt.activity_deductible_use_percentage&.to_s("F"),
              share&.recorded_use_amount_aud&.to_s("F"), receipt.transaction_id,
              receipt_files.fetch(receipt.id).fetch(:path) ])
          end
        end
        transaction_records.each do |record|
          transaction = record.transaction
          shares = record.split.shares.presence || [ nil ]
          shares.each do |share|
            next if share && report.entity && share.entity.id != report.entity.id

            paths = transaction.attachments.map { |attachment| attachment_files.fetch(attachment.id).fetch(:path) }
            write.call([ nil, transaction.property_account.name, record.status,
              share&.entity&.name, share&.period&.id, share&.period&.start_on&.iso8601,
              share&.period&.end_on&.iso8601, share&.period&.source_ref, share&.share_percent&.to_s("F"),
              share&.gross_amount_aud&.to_s("F"), transaction.deductible_use_percentage&.to_s("F"),
              share&.recorded_use_amount_aud&.to_s("F"), transaction.id, paths.join("; ") ])
          end
        end
      end
    end
end
