require "test_helper"

class FinancialEntityTest < ActiveSupport::TestCase
  setup do
    @family = users(:family_admin).family
    @person = @family.financial_entities.create!(name: "Alex", kind: "personal")
    @business = @family.financial_entities.create!(name: "Workshop", kind: "business")
  end

  test "links a sole trader business to its individual tax owner" do
    assert @business.update(sole_trader_tax_owner: @person)
    assert_equal @person, @business.reload.sole_trader_tax_owner
  end

  test "rejects a tax owner from another family or a non-personal entity" do
    other_family_person = users(:empty).family.financial_entities.create!(name: "Other person", kind: "personal")
    trust = @family.financial_entities.create!(name: "Trust", kind: "trust")

    assert_not @business.update(sole_trader_tax_owner: other_family_person)
    assert_not @business.update(sole_trader_tax_owner: trust)
    assert_not @business.update(sole_trader_tax_owner_id: SecureRandom.uuid)
    assert_nil @business.reload.sole_trader_tax_owner
  end

  test "does not assign an individual tax owner to a non-business entity" do
    household = @family.financial_entities.create!(name: "Household", kind: "household")

    assert_not household.update(sole_trader_tax_owner: @person)
    assert_nil household.reload.sole_trader_tax_owner
  end

  test "keeps a linked tax owner personal until the business link is cleared" do
    @business.update!(sole_trader_tax_owner: @person)

    assert_not @person.update(kind: "trust")
    assert_equal "personal", @person.reload.kind

    @business.update!(sole_trader_tax_owner: nil)
    assert @person.update(kind: "trust")
  end
end
