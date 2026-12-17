require "test_helper"

class GmailReceiptClientTest < ActiveSupport::TestCase
  test "network errors become safe errors for receipt collection status" do
    Net::HTTP.stub(:start, ->(*) { raise SocketError, "private network detail" }) do
      error = assert_raises(GmailReceiptClient::Error) do
        GmailReceiptClient.execute(URI("https://gmail.googleapis.com"), Net::HTTP::Get.new("/"))
      end

      assert_equal "Gmail network request failed", error.message
    end
  end
end
