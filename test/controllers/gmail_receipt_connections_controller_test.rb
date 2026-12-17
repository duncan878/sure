require "test_helper"

class GmailReceiptConnectionsControllerTest < ActionDispatch::IntegrationTest
  setup do
    sign_in @user = users(:family_admin)
  end

  test "authorization uses a one-time state and read-only Gmail scope" do
    with_env_overrides(GMAIL_CLIENT_ID: "test-client", GMAIL_CLIENT_SECRET: "test-secret",
      GMAIL_REDIRECT_URI: "https://example.test/gmail_receipt_connection/callback") do
      post gmail_receipt_connection_path
      assert_redirected_to(/accounts\.google\.com/)
      uri = URI.parse(response.location)
      query = URI.decode_www_form(uri.query).to_h
      assert_equal GmailReceiptClient::SCOPE, query.fetch("scope")
      assert_equal "offline", query.fetch("access_type")
      assert query.fetch("state").present?
    end
  end

  test "callback refuses a mismatched state without making a connection" do
    assert_no_difference "GmailReceiptConnection.count" do
      get callback_gmail_receipt_connection_path, params: { state: "wrong", code: "fake" }
    end
    assert_redirected_to receipts_path
  end

  test "disconnect retains imported receipts" do
    connection = GmailReceiptConnection.create!(family: @user.family, user: @user,
      mailbox_email: "owner@example.com", refresh_token: "test token")
    receipt = @user.family.receipts.create!(user: @user, name: "invoice.pdf",
      file: { io: StringIO.new("pdf"), filename: "invoice.pdf", content_type: "application/pdf" })

    delete gmail_receipt_connection_path
    assert_nil GmailReceiptConnection.find_by(id: connection.id)
    assert receipt.reload.file.attached?
  end
end
