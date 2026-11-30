class AddFinancialEntitiesAndReceipts < ActiveRecord::Migration[8.1]
  def change
    create_table :financial_entities, id: :uuid do |t|
      t.references :family, type: :uuid, null: false, foreign_key: true
      t.string :name, null: false
      t.string :kind, null: false
      t.timestamps
    end
    add_index :financial_entities, [ :family_id, :name ], unique: true
    add_index :financial_entities, [ :id, :family_id ], unique: true

    add_reference :accounts, :financial_entity, type: :uuid
    add_foreign_key :accounts, :financial_entities,
      column: [ :financial_entity_id, :family_id ], primary_key: [ :id, :family_id ]
    add_reference :transactions, :financial_entity, type: :uuid, foreign_key: true

    create_table :receipts, id: :uuid do |t|
      t.references :family, type: :uuid, null: false, foreign_key: true
      t.references :user, type: :uuid, null: false, foreign_key: true
      t.references :financial_entity, type: :uuid
      t.references :transaction, type: :uuid, foreign_key: true
      t.string :name, null: false
      t.date :purchased_on
      t.text :notes
      t.timestamps
    end
    add_index :receipts, [ :family_id, :transaction_id ]
    add_index :receipts, [ :family_id, :created_at ]
    add_foreign_key :receipts, :financial_entities,
      column: [ :financial_entity_id, :family_id ], primary_key: [ :id, :family_id ]
  end
end
