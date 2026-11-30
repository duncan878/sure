class AddSoleTraderTaxOwnerToFinancialEntities < ActiveRecord::Migration[8.1]
  def change
    add_reference :financial_entities, :sole_trader_tax_owner, type: :uuid, index: true
    add_foreign_key :financial_entities, :financial_entities,
      column: [ :sole_trader_tax_owner_id, :family_id ], primary_key: [ :id, :family_id ],
      name: "fk_financial_entities_sole_trader_tax_owner"
    add_check_constraint :financial_entities, "sole_trader_tax_owner_id IS NULL OR kind = 'business'",
      name: "chk_sole_trader_tax_owner_business"
  end
end
