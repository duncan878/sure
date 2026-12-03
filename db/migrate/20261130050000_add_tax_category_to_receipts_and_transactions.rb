class AddTaxCategoryToReceiptsAndTransactions < ActiveRecord::Migration[8.1]
  def change
    add_column :receipts, :tax_category_code, :string
    add_column :transactions, :tax_category_code, :string

    add_index :receipts, [ :family_id, :tax_category_code ]
    add_index :transactions, :tax_category_code
  end
end
