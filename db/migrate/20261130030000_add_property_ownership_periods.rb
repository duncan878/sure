class AddPropertyOwnershipPeriods < ActiveRecord::Migration[8.1]
  def change
    add_index :accounts, [ :id, :family_id ], unique: true, name: "idx_accounts_id_family_for_property_ownership"

    create_table :property_ownership_periods, id: :uuid, default: -> { "gen_random_uuid()" } do |t|
      t.uuid :family_id, null: false
      t.uuid :property_account_id, null: false
      t.uuid :financial_entity_id, null: false
      t.integer :share_bps, null: false
      t.date :start_on, null: false
      t.date :end_on
      t.string :source_ref, limit: 500
      t.timestamps
    end

    add_index :property_ownership_periods, [ :property_account_id, :financial_entity_id, :start_on ],
      unique: true, name: "idx_property_ownership_owner_start"
    add_index :property_ownership_periods, [ :family_id, :property_account_id, :start_on ],
      name: "idx_property_ownership_family_property_start"
    add_foreign_key :property_ownership_periods, :families
    add_foreign_key :property_ownership_periods, :accounts,
      column: [ :property_account_id, :family_id ], primary_key: [ :id, :family_id ]
    add_foreign_key :property_ownership_periods, :financial_entities,
      column: [ :financial_entity_id, :family_id ], primary_key: [ :id, :family_id ]
    add_check_constraint :property_ownership_periods, "share_bps BETWEEN 1 AND 10000", name: "chk_property_ownership_share"
    add_check_constraint :property_ownership_periods, "end_on IS NULL OR end_on >= start_on", name: "chk_property_ownership_dates"
  end
end
