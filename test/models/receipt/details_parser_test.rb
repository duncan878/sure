require "test_helper"

class Receipt::DetailsParserTest < ActiveSupport::TestCase
  test "reads an Australian purchase date and final total" do
    details = Receipt::DetailsParser.call("TAX INVOICE\nBUNNINGS WAREHOUSE\nDate 28/11/2026\nSubtotal $12.00\nGST $1.20\nTOTAL $13.20\n")

    assert_equal "BUNNINGS WAREHOUSE", details[:name]
    assert_equal Date.new(2026, 11, 28), details[:date]
    assert_equal BigDecimal("13.20"), details[:amount]
  end

  test "leaves ambiguous text without a labelled total unfilled" do
    details = Receipt::DetailsParser.call("Item $10.00\nCard $10.00\n")

    assert_nil details[:name]
    assert_nil details[:date]
    assert_nil details[:amount]
  end

  test "does not suggest generic headings or contact details as a name" do
    details = Receipt::DetailsParser.call("TAX INVOICE\nwww.example.com\nABN 123456789\nDate 2026-11-28\nTOTAL $13.20")

    assert_nil details[:name]
  end
end
