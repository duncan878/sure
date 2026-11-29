require "test_helper"

class ExtractReceiptDetailsJobTest < ActiveJob::TestCase
  test "stores only review suggestions and preserves the original receipt" do
    user = users(:family_admin)
    receipt = user.family.receipts.new(user:, name: "Shop receipt")
    receipt.file.attach(io: StringIO.new("test receipt bytes"), filename: "receipt.png", content_type: "image/png")
    receipt.save!
    original = receipt.file.download
    Receipt::TextExtractor.expects(:call).with(receipt).returns("BUNNINGS WAREHOUSE\nDate 28/11/2026\nGST $1.20\nTOTAL $13.20")

    ExtractReceiptDetailsJob.perform_now(receipt)

    assert_equal "complete", receipt.reload.extraction_status
    assert_equal "BUNNINGS WAREHOUSE", receipt.suggested_name
    assert_equal "Shop receipt", receipt.name
    assert_equal Date.new(2026, 11, 28), receipt.suggested_purchased_on
    assert_equal BigDecimal("13.20"), receipt.suggested_amount
    assert_equal BigDecimal("1.20"), receipt.suggested_gst_amount_aud
    assert_nil receipt.gst_shown_amount_aud
    assert_nil receipt.purchased_on
    assert_nil receipt.transaction_id
    assert_equal original, receipt.file.download
  end
end
