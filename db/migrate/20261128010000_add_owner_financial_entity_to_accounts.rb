class AddOwnerFinancialEntityToAccounts < ActiveRecord::Migration[8.1]
  def change
    add_reference :accounts, :owner_financial_entity, type: :uuid
    add_foreign_key :accounts, :financial_entities,
      column: [ :owner_financial_entity_id, :family_id ], primary_key: [ :id, :family_id ]
  end
end
