require "test_helper"

class ExtractReceiptDetailsJobTest < ActiveJob::TestCase
  test "stores only review suggestions and preserves the original receipt" do
    user = users(:family_admin)
    receipt = user.family.receipts.new(user:, name: "Shop receipt")
    receipt.file.attach(io: StringIO.new("test receipt bytes"), filename: "receipt.png", content_type: "image/png")
    receipt.save!
    original = receipt.file.download
    Receipt::TextExtractor.expects(:call).with(receipt).returns("BUNNINGS WAREHOUSE\nABN 51 824 753 556\nDate 28/11/2026\nGST $1.20\nTOTAL $13.20")
    Receipt::TextExtractor.expects(:totals_text).never

    ExtractReceiptDetailsJob.perform_now(receipt)

    assert_equal "complete", receipt.reload.extraction_status
    assert_equal "BUNNINGS WAREHOUSE", receipt.suggested_name
    assert_equal "Shop receipt", receipt.name
    assert_equal Date.new(2026, 11, 28), receipt.suggested_purchased_on
    assert_equal BigDecimal("13.20"), receipt.suggested_amount
    assert_equal BigDecimal("1.20"), receipt.suggested_gst_amount_aud
    assert_equal "51824753556", receipt.suggested_supplier_abn
    assert_nil receipt.supplier_abn
    assert_nil receipt.gst_shown_amount_aud
    assert_nil receipt.purchased_on
    assert_nil receipt.transaction_id
    assert_equal original, receipt.file.download
  end

  test "uses focused local OCR for a printed GST suggestion without recording a claim" do
    user = users(:family_admin)
    receipt = user.family.receipts.new(user:, name: "Hardware receipt")
    receipt.file.attach(io: StringIO.new("test receipt bytes"), filename: "receipt.png", content_type: "image/png")
    receipt.save!
    Receipt::TextExtractor.expects(:call).with(receipt).returns("HARDWARE SHOP\nDate 28/11/2026\nTotal\n$308.33\nGST INCLUDED IN THE TOTAL\n$308.38.05\n$308.33")
    Receipt::TextExtractor.expects(:totals_text).with(receipt).returns("GST INCLUDED IN THE TOTAL\n$308.33\n$308.33\n$28.05\n$308.33")

    ExtractReceiptDetailsJob.perform_now(receipt)

    assert_equal BigDecimal("28.05"), receipt.reload.suggested_gst_amount_aud
    assert_nil receipt.gst_shown_amount_aud
    assert_equal "Hardware receipt", receipt.name
  end
end
