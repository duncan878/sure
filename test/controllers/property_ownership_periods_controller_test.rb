require "test_helper"

class PropertyOwnershipPeriodsControllerTest < ActionDispatch::IntegrationTest
  setup do
    sign_in @user = users(:family_admin)
    @property = accounts(:property)
    @entity = @user.family.financial_entities.create!(name: "Legal owner", kind: "personal")
  end

  test "adds updates and removes a dated share from financial entity settings" do
    get financial_entities_path
    assert_response :success
    assert_select "#property-ownership form[action='#{property_ownership_periods_path}']"

    assert_difference "PropertyOwnershipPeriod.count", 1 do
      post property_ownership_periods_path, params: { property_ownership_period: {
        property_account_id: @property.id, financial_entity_id: @entity.id, share_percent: "50",
        start_on: "2020-01-01", source_ref: "Title record"
      } }
    end
    period = @user.family.property_ownership_periods.last
    assert_redirected_to financial_entities_path(anchor: "property-ownership")
    assert_equal 5000, period.share_bps
    assert_equal "Title record", period.source_ref

    patch property_ownership_period_path(period), params: { property_ownership_period: {
      financial_entity_id: @entity.id, share_percent: "75", start_on: "2020-01-01", end_on: "2026-06-30"
    } }
    assert_equal 7500, period.reload.share_bps
    assert_equal Date.new(2026, 6, 30), period.end_on

    assert_difference "PropertyOwnershipPeriod.count", -1 do
      delete property_ownership_period_path(period)
    end
    assert_redirected_to financial_entities_path(anchor: "property-ownership")
  end

  test "rejects a foreign property and a business as legal owner" do
    other_user = users(:empty)
    foreign_property = other_user.family.accounts.create!(
      owner: other_user, name: "Private house", accountable: Property.new, balance: 0, currency: "AUD")
    assert_no_difference "PropertyOwnershipPeriod.count" do
      post property_ownership_periods_path, params: { property_ownership_period: {
        property_account_id: foreign_property.id, financial_entity_id: @entity.id,
        share_percent: "50", start_on: "2020-01-01"
      } }
    end
    assert_response :not_found

    business = @user.family.financial_entities.create!(name: "Sole trader", kind: "business")
    post property_ownership_periods_path, params: { property_ownership_period: {
      property_account_id: @property.id, financial_entity_id: business.id,
      share_percent: "50", start_on: "2020-01-01"
    } }
    assert_redirected_to financial_entities_path(anchor: "property-ownership")
    assert_equal 0, PropertyOwnershipPeriod.count
  end
end
