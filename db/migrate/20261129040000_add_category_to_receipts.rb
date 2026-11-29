class AddCategoryToReceipts < ActiveRecord::Migration[8.1]
  def change
    add_index :categories, [ :id, :family_id ], unique: true
    add_reference :receipts, :category, type: :uuid
    add_foreign_key :receipts, :categories,
      column: [ :category_id, :family_id ], primary_key: [ :id, :family_id ]
  end
end
