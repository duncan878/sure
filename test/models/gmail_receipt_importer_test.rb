require "test_helper"

class GmailReceiptImporterTest < ActiveSupport::TestCase
  class FakeClient
    attr_reader :attachment_reads

    def initialize(bytes)
      @bytes = bytes
      @attachment_reads = 0
    end

    def labels
      [ { "id" => "Label_123", "name" => "Sure Receipts" } ]
    end

    def messages(label_id:, page_token: nil)
      raise "wrong label" unless label_id == "Label_123" && page_token.nil?

      { "messages" => [ { "id" => "message_1" } ] }
    end

    def message(id)
      raise "wrong message" unless id == "message_1"

      { "payload" => { "parts" => [
        { "filename" => "invoice.pdf", "mimeType" => "application/pdf",
          "body" => { "size" => @bytes.bytesize, "attachmentId" => "part_1" } },
        { "filename" => "tracking.html", "mimeType" => "text/html",
          "body" => { "size" => 5, "attachmentId" => "part_2" } }
      ] } }
    end

    def attachment(message_id, attachment_id)
      raise "wrong attachment" unless message_id == "message_1" && attachment_id == "part_1"

      @attachment_reads += 1
      { "data" => Base64.urlsafe_encode64(@bytes) }
    end
  end

  test "imports labelled supported attachment once and keeps it in the receipt inbox" do
    user = users(:family_admin)
    connection = GmailReceiptConnection.create!(family: user.family, user:, mailbox_email: "owner@example.com", refresh_token: "test token")
    client = FakeClient.new("sample pdf bytes")

    assert_difference -> { user.family.receipts.count }, 1 do
      GmailReceiptImporter.new(connection, client:).call
    end
    receipt = user.family.receipts.find_by!(name: "invoice.pdf")
    assert_equal user, receipt.user
    assert_equal "sample pdf bytes", receipt.file.download
    assert_match(/\Agmail:[0-9a-f]{64}\z/, receipt.source_key)
    assert_nil connection.reload.last_error_code

    assert_no_difference -> { user.family.receipts.count } do
      GmailReceiptImporter.new(connection, client:).call
    end
    assert_equal 1, client.attachment_reads
  end

  test "missing Gmail label does not scan the mailbox" do
    user = users(:family_admin)
    connection = GmailReceiptConnection.create!(family: user.family, user:, mailbox_email: "owner@example.com", refresh_token: "test token")
    client = Object.new
    def client.labels = []

    assert_raises(GmailReceiptClient::Error) { GmailReceiptImporter.new(connection, client:).call }
    assert_nil connection.reload.last_synced_at
    assert_match(/not found/, connection.last_error_code)
  end
end
