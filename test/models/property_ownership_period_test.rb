require "test_helper"

class PropertyOwnershipPeriodTest < ActiveSupport::TestCase
  setup do
    @family = users(:family_admin).family
    @property = accounts(:property)
    @duncan = @family.financial_entities.create!(name: "Duncan owner", kind: "personal")
    @milly = @family.financial_entities.create!(name: "Milly owner", kind: "personal")
  end

  test "records dated legal shares without changing account activity" do
    period = @family.property_ownership_periods.new(
      property_account: @property, financial_entity: @duncan, start_on: Date.new(2020, 1, 1))
    period.share_percent = "50.25"

    assert period.save_with_account_lock!
    assert_equal 5025, period.share_bps
    assert_equal BigDecimal("50.25"), period.share_percent
    assert_nil @property.reload.financial_entity_id
    assert_nil @property.owner_financial_entity_id
  end

  test "rejects overlapping shares above 100 percent and same-owner overlaps" do
    first = create_period(@duncan, 6000, Date.new(2020, 1, 1))
    too_much = @family.property_ownership_periods.new(
      property_account: @property, financial_entity: @milly, share_bps: 5000, start_on: Date.new(2021, 1, 1))
    assert_not too_much.valid?
    assert too_much.errors[:share_bps].present?

    duplicate_owner = @family.property_ownership_periods.new(
      property_account: @property, financial_entity: @duncan, share_bps: 4000, start_on: Date.new(2022, 1, 1))
    assert_not duplicate_owner.valid?
    assert duplicate_owner.errors[:base].present?

    first.update!(end_on: Date.new(2021, 12, 31))
    assert create_period(@duncan, 4000, Date.new(2022, 1, 1)).persisted?
  end

  test "accepts partial ownership and rejects invalid owner kinds or family links" do
    assert create_period(@duncan, 5000, Date.new(2020, 1, 1)).persisted?
    business = @family.financial_entities.create!(name: "Sole trader", kind: "business")
    period = @family.property_ownership_periods.new(
      property_account: @property, financial_entity: business, share_bps: 2500, start_on: Date.new(2020, 1, 1))
    assert_not period.valid?
    assert period.errors[:financial_entity].present?

    period.financial_entity = users(:empty).family.financial_entities.create!(name: "Foreign", kind: "personal")
    assert_not period.valid?
    assert period.errors[:financial_entity].present?

    period.financial_entity = @milly
    period.property_account = accounts(:other_asset)
    assert_not period.valid?
    assert period.errors[:property_account].present?
  end

  test "preserves ownership facts when an account or entity is edited" do
    period = create_period(@duncan, 5000, Date.new(2020, 1, 1))

    assert_not @duncan.update(kind: "business")
    assert @duncan.errors[:kind].present?
    assert_not @property.destroy
    assert @property.errors[:base].present?
    assert_equal period, PropertyOwnershipPeriod.find(period.id)
  end

  test "requires whole basis points and valid dates" do
    period = @family.property_ownership_periods.new(
      property_account: @property, financial_entity: @duncan,
      start_on: Date.new(2026, 7, 1), end_on: Date.new(2026, 6, 30))
    period.share_percent = "33.333"
    assert_not period.valid?
    assert period.errors[:share_bps].present?
    assert period.errors[:end_on].present?
  end

  private

    def create_period(entity, share_bps, start_on)
      @family.property_ownership_periods.create!(
        property_account: @property, financial_entity: entity, share_bps:, start_on:)
    end
end
