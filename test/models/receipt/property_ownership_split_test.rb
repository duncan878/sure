require "test_helper"

class Receipt::PropertyOwnershipSplitTest < ActiveSupport::TestCase
  setup do
    @family = users(:family_admin).family
    @property = accounts(:property)
    @duncan = @family.financial_entities.create!(name: "Duncan", kind: "personal")
    @milly = @family.financial_entities.create!(name: "Milly", kind: "personal")
    @receipt = @family.receipts.new(property_account: @property, purchased_on: Date.new(2026, 7, 1),
      recorded_amount: BigDecimal("10.01"), amount_currency: "AUD")
  end

  test "splits a confirmed AUD receipt across complete dated shares to the cent" do
    create_period(@duncan, 6000)
    create_period(@milly, 4000)

    split = split_for(@receipt)

    assert split.ready?
    assert_equal Date.new(2026, 7, 1), split.date
    assert_equal 10_000, split.total_share_bps
    assert_equal [ [ "Duncan", BigDecimal("6.01") ], [ "Milly", BigDecimal("4.00") ] ],
      split.shares.map { |share| [ share.entity.name, share.gross_amount_aud ] }
    assert_equal @receipt.recorded_amount, split.shares.sum(&:gross_amount_aud)
  end

  test "does not allocate using an OCR date or a date without ownership records" do
    create_period(@duncan, 10_000)
    @receipt.purchased_on = nil
    @receipt.suggested_purchased_on = Date.new(2026, 7, 1)

    assert_equal :missing_date, split_for(@receipt).status

    @receipt.purchased_on = Date.new(2026, 6, 30)
    assert_equal :missing_shares, split_for(@receipt).status

    @receipt.purchased_on = Date.new(2026, 7, 1)
    assert split_for(@receipt).ready?
  end

  test "withholds gross amounts until shares and AUD total are confirmed" do
    create_period(@duncan, 6000)
    incomplete = split_for(@receipt)
    assert_equal :incomplete_shares, incomplete.status
    assert_equal BigDecimal("60"), incomplete.total_share_percent
    assert_nil incomplete.shares.first.gross_amount_aud

    create_period(@milly, 4000)
    @receipt.recorded_amount = nil
    assert_equal :missing_amount, split_for(@receipt).status

    @receipt.recorded_amount = BigDecimal("10.01")
    @receipt.amount_currency = "EUR"
    assert_equal :non_aud_amount, split_for(@receipt).status
    assert split_for(@receipt).shares.all? { |share| share.gross_amount_aud.nil? }
  end

  test "selects the ownership periods covering the confirmed purchase date" do
    create_period(@duncan, 6000, start_on: Date.new(2025, 1, 1), end_on: Date.new(2026, 6, 30))
    create_period(@milly, 4000, start_on: Date.new(2025, 1, 1), end_on: Date.new(2026, 6, 30))
    create_period(@duncan, 5000)
    create_period(@milly, 5000)

    split = split_for(@receipt)

    assert split.ready?
    assert_equal [ BigDecimal("5.01"), BigDecimal("5.00") ], split.shares.map(&:gross_amount_aud)
  end

  private

    def create_period(entity, share_bps, start_on: Date.new(2026, 7, 1), end_on: nil)
      @family.property_ownership_periods.create!(property_account: @property, financial_entity: entity,
        share_bps:, start_on:, end_on:)
    end

    def split_for(receipt)
      Receipt::PropertyOwnershipSplit.call(receipt, periods: @family.property_ownership_periods.includes(:financial_entity).to_a)
    end
end
