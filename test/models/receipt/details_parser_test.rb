require "test_helper"

class Receipt::DetailsParserTest < ActiveSupport::TestCase
  test "reads an Australian purchase date and final total" do
    details = Receipt::DetailsParser.call("TAX INVOICE\nBUNNINGS WAREHOUSE\nABN 51 824 753 556\nDate 28/11/2026\nSubtotal $12.00\nGST $1.20\nTOTAL $13.20\n")

    assert_equal "BUNNINGS WAREHOUSE", details[:name]
    assert_equal Date.new(2026, 11, 28), details[:date]
    assert_equal BigDecimal("13.20"), details[:amount]
    assert_equal BigDecimal("1.20"), details[:gst]
    assert_equal "51824753556", details[:supplier_abn]
  end

  test "ignores an ABN with a bad checksum and unrelated unlabelled numbers" do
    details = Receipt::DetailsParser.call("SHOP\nABN 51 824 753 557\nCard 51824753556\nTOTAL $13.20")

    assert_nil details[:supplier_abn]
  end

  test "leaves ambiguous text without a labelled total unfilled" do
    details = Receipt::DetailsParser.call("Item $10.00\nCard $10.00\n")

    assert_nil details[:name]
    assert_nil details[:date]
    assert_nil details[:amount]
    assert_nil details[:gst]
  end

  test "does not suggest a supplier from isolated weak OCR text" do
    details = Receipt::DetailsParser.call("ip ale\nshowing unclear text\n")

    assert_nil details[:name]
    assert_nil details[:date]
    assert_nil details[:amount]
  end

  test "reads a separated total repeated after other OCR amounts" do
    details = Receipt::DetailsParser.call(<<~TEXT)
      SUNNINGE
      warehouse
      Fri 17/07/2026 09:32:04 AM
      22 a SubTotal:
      Total
      GST INCLUDED IN THE TOTAL
      $3.14
      $1.27
      $74.21
      $74.26.01
      $74.21
    TEXT

    assert_equal "Bunnings Warehouse", details[:name]
    assert_equal Date.new(2026, 7, 17), details[:date]
    assert_equal BigDecimal("74.21"), details[:amount]
    assert_nil details[:gst]
  end

  test "reads an amount immediately after a separate total label" do
    details = Receipt::DetailsParser.call("STORE\nTotal\n$22.55\nGST included in the total $2.05")

    assert_equal BigDecimal("22.55"), details[:amount]
    assert_equal BigDecimal("2.05"), details[:gst]
  end

  test "reads a separated printed GST amount from focused totals OCR" do
    text = <<~TEXT
      HARDWARE SHOP
      GST INCLUDED IN THE TOTAL
      EFT
      SAVINGS
      $1.38
      $308.33
      $308.33
      $28.05
      $308.33
    TEXT

    assert_equal BigDecimal("28.05"), Receipt::DetailsParser.gst_from_totals_text(text, total: BigDecimal("308.33"))
  end

  test "does not guess GST from ambiguous focused amounts" do
    text = "GST INCLUDED IN THE TOTAL\n$308.33\n$20.00\n$10.00\n$308.33"

    assert_nil Receipt::DetailsParser.gst_from_totals_text(text, total: BigDecimal("308.33"))
  end

  test "does not guess a separated total from unrelated amounts" do
    details = Receipt::DetailsParser.call("STORE\nTotal\nGST included\n$2.05\n$18.00\n")

    assert_nil details[:amount]
  end

  test "uses the final labelled total when several are present" do
    details = Receipt::DetailsParser.call("STORE\nTotal\n$10.00\nAdjustment\nTotal\n$8.00")

    assert_equal BigDecimal("8.00"), details[:amount]
  end

  test "does not mistake tax or savings totals for the amount paid" do
    details = Receipt::DetailsParser.call("SHOP\nTOTAL $13.20\nTOTAL GST $1.20\nTOTAL SAVINGS $2.00")

    assert_equal BigDecimal("13.20"), details[:amount]
    assert_equal BigDecimal("1.20"), details[:gst]
  end

  test "does not suggest generic headings or contact details as a name" do
    details = Receipt::DetailsParser.call("TAX INVOICE\nwww.example.com\nABN 123456789\nDate 2026-11-28\nTOTAL $13.20")

    assert_nil details[:name]
  end

  test "suggests only an explicit GST amount and ignores a rate or inclusive-price statement" do
    details = Receipt::DetailsParser.call("SHOP\nGST 10% $1.20\nTOTAL $13.20")
    assert_equal BigDecimal("1.20"), details[:gst]

    details = Receipt::DetailsParser.call("SHOP\nGST 10.00%\nTOTAL $13.20 includes GST")
    assert_nil details[:gst]
  end

  test "reads ISO and named Australian purchase dates" do
    iso = Receipt::DetailsParser.call("SHOP\nDate 2026-11-28\nTOTAL $13.20")
    named = Receipt::DetailsParser.call("SHOP\nPurchased 28 Nov 2026\nTOTAL $13.20")
    abbreviated_year = Receipt::DetailsParser.call("SHOP\n28 November 26\nTOTAL $13.20")

    [ iso, named, abbreviated_year ].each do |details|
      assert_equal Date.new(2026, 11, 28), details[:date]
      assert_equal "SHOP", details[:name]
    end
  end

  test "rejects invalid and implausible printed dates" do
    invalid = Receipt::DetailsParser.call("SHOP\nDate 31/02/2026\nTOTAL $13.20")
    distant = Receipt::DetailsParser.call("SHOP\nDate 2035-11-28\nTOTAL $13.20")

    assert_nil invalid[:date]
    assert_nil distant[:date]
  end
end
