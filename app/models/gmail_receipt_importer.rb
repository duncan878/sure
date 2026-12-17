require "base64"
require "digest"
require "stringio"

class GmailReceiptImporter
  LABEL_NAME = "Sure Receipts".freeze
  MAX_PAGES = 50
  MIME_TYPES = Receipt::ALLOWED_CONTENT_TYPES.freeze

  def initialize(connection, client: GmailReceiptClient.new(connection:))
    @connection = connection
    @client = client
  end

  def call
    label = @client.labels.find { |item| item["name"] == LABEL_NAME }
    raise GmailReceiptClient::Error, "Gmail label '#{LABEL_NAME}' was not found" unless label

    page_token = nil
    pages = 0
    loop do
      result = @client.messages(label_id: label.fetch("id"), page_token:)
      Array(result["messages"]).each { |item| import_message(item.fetch("id")) }
      pages += 1
      page_token = result["nextPageToken"]
      break if page_token.blank?
      raise GmailReceiptClient::Error, "Gmail label has more than 5,000 messages; narrow the label" if pages >= MAX_PAGES
    end
    @connection.update!(last_synced_at: Time.current, last_error_code: nil)
  rescue GmailReceiptClient::Error => error
    @connection.update!(last_error_code: error.message.first(200))
    raise
  end

  private

    def import_message(message_id)
      message = @client.message(message_id)
      parts(message.fetch("payload", {})).each do |part|
        mime = part["mimeType"].to_s.downcase
        next unless MIME_TYPES.include?(mime)
        filename = part["filename"].to_s
        next if filename.blank?

        body = part.fetch("body", {})
        next if body["size"].to_i > Receipt::MAX_FILE_SIZE

        attachment_id = body["attachmentId"]
        source_part = attachment_id.presence || "inline:#{Digest::SHA256.hexdigest(body['data'].to_s)}"
        source_key = "gmail:#{Digest::SHA256.hexdigest([ @connection.mailbox_email.downcase, message_id, source_part ].join(':'))}"
        next if @connection.family.receipts.exists?(source_key:)

        data = attachment_id.present? ? @client.attachment(message_id, attachment_id)["data"] : body["data"]
        next if data.blank?
        bytes = Base64.urlsafe_decode64(data)
        next if bytes.bytesize > Receipt::MAX_FILE_SIZE

        @connection.with_lock do
          next if @connection.family.receipts.exists?(source_key:)

          receipt = @connection.family.receipts.new(
            user: @connection.user, source_key:, name: filename.first(255),
            notes: "Imported from Gmail label #{LABEL_NAME}", extraction_status: "pending"
          )
          receipt.file.attach(io: StringIO.new(bytes), filename:, content_type: mime)
          receipt.save!
          ExtractReceiptDetailsJob.perform_later(receipt)
        end
      rescue ArgumentError
        raise GmailReceiptClient::Error, "Gmail returned invalid attachment data"
      end
    end

    def parts(payload)
      [ payload, *Array(payload["parts"]).flat_map { |child| parts(child) } ]
    end
end
