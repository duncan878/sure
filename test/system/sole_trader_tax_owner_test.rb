require "application_system_test_case"

class SoleTraderTaxOwnerTest < ApplicationSystemTestCase
  setup do
    sign_in @user = users(:family_admin)
  end

  test "assigns a sole trader to an individual return on a phone" do
    individual = @user.family.financial_entities.create!(name: "Alex", kind: "personal")
    business = @user.family.financial_entities.create!(name: "Workshop", kind: "business")
    page.current_window.resize_to(390, 844)

    visit financial_entities_path
    within "form[action='#{financial_entity_path(business)}']" do
      select individual.name, from: "Sole trader individual tax return"
      click_button "Save"
    end

    assert_current_path financial_entities_path
    assert_text "Sole trader result belongs with Alex's individual tax return."
    assert_equal individual, business.reload.sole_trader_tax_owner
  end
end
