class PreserveReceiptsAfterUserRemoval < ActiveRecord::Migration[8.1]
  def change
    change_column_null :receipts, :user_id, true
    remove_foreign_key :receipts, :users
    add_foreign_key :receipts, :users, on_delete: :nullify
  end
end
