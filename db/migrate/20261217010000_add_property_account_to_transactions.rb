class AddPropertyAccountToTransactions < ActiveRecord::Migration[8.1]
  def change
    add_reference :transactions, :property_account, type: :uuid, index: true,
      foreign_key: { to_table: :accounts, on_delete: :nullify }
  end
end
