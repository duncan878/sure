class AddReceiptExtractionSuggestions < ActiveRecord::Migration[8.1]
  def change
    add_column :receipts, :extraction_status, :string, default: "unprocessed", null: false
    add_column :receipts, :suggested_purchased_on, :date
    add_column :receipts, :suggested_amount, :decimal, precision: 19, scale: 4
  end
end
