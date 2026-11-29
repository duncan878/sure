require "application_system_test_case"

class PropertyOwnershipTest < ApplicationSystemTestCase
  setup do
    sign_in @user = users(:family_admin)
  end

  test "records a property's legal owner share from financial entity settings" do
    owner = @user.family.financial_entities.create!(name: "Duncan legal owner", kind: "personal")
    page.current_window.resize_to(390, 844)

    visit financial_entities_path
    within "#property-ownership article", text: "123 Maybe Court" do
      select owner.name, from: "Legal owner"
      fill_in "Ownership share (%)", with: "50"
      fill_in "From date", with: "2020-01-01"
      find("button", text: "Add ownership share", visible: :all).scroll_to(:center).click
    end

    assert_text "Recorded ownership today: 50.00%"
    period = @user.family.property_ownership_periods.find_by!(financial_entity: owner)
    assert_equal accounts(:property), period.property_account
    assert_equal 5000, period.share_bps
  end
end
