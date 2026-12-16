class AddSupplierAbnToReceipts < ActiveRecord::Migration[8.1]
  def change
    add_column :receipts, :supplier_abn, :string
    add_column :receipts, :suggested_supplier_abn, :string
  end
end
