class AddSuggestedNameToReceipts < ActiveRecord::Migration[8.1]
  def change
    add_column :receipts, :suggested_name, :string
  end
end
