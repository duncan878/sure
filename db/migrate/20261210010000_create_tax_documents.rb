class CreateTaxDocuments < ActiveRecord::Migration[8.1]
  def change
    create_table :tax_documents, id: :uuid do |t|
      t.references :family, type: :uuid, null: false, foreign_key: true
      t.references :user, type: :uuid, null: true, foreign_key: { on_delete: :nullify }
      t.references :financial_entity, type: :uuid
      t.string :name, null: false
      t.integer :financial_year, null: false
      t.string :tax_category_code
      t.date :document_on
      t.text :notes
      t.timestamps
    end

    add_index :tax_documents, [ :family_id, :financial_year, :created_at ]
    add_index :tax_documents, [ :family_id, :financial_entity_id, :financial_year ], name: "index_tax_documents_on_entity_and_year"
    add_check_constraint :tax_documents, "financial_year BETWEEN 1900 AND 2100", name: "chk_tax_documents_financial_year"
    add_foreign_key :tax_documents, :financial_entities,
      column: [ :financial_entity_id, :family_id ], primary_key: [ :id, :family_id ]
  end
end
