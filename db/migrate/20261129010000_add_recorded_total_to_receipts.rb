class AddRecordedTotalToReceipts < ActiveRecord::Migration[8.1]
  def change
    add_column :receipts, :recorded_amount, :decimal, precision: 19, scale: 4
    add_column :receipts, :amount_currency, :string, default: "AUD", null: false
  end
end
