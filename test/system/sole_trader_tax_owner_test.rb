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

  test "opens linked business evidence from the individual tax view on a phone" do
    individual = @user.family.financial_entities.create!(name: "Alex", kind: "personal")
    business = @user.family.financial_entities.create!(name: "Workshop", kind: "business",
      sole_trader_tax_owner: individual)
    transactions(:one).update!(financial_entity: business, tax_category_code: "business_repairs")
    transactions(:one).entry.update!(date: Date.new(2026, 8, 10))
    page.current_window.resize_to(390, 844)

    visit tax_evidence_path(financial_year: 2026, financial_entity_id: individual.id)

    page.execute_script("document.querySelector('#linked-sole-traders').scrollIntoView({ block: 'start' })")
    within "#linked-sole-traders" do
      assert_text "Workshop"
      assert_text "Recorded net activity"
      screenshot = Rails.root.join("tmp/screenshots/sole-trader-tax-reference-mobile.png")
      FileUtils.mkdir_p(screenshot.dirname)
      page.save_screenshot(screenshot)
      click_link "Workshop"
    end

    assert_current_path tax_evidence_path(financial_year: 2026, financial_entity_id: business.id)
    assert_selector "h1", text: "Tax evidence"
  end
end
