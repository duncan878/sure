class AddGmailReceiptCollection < ActiveRecord::Migration[8.1]
  def change
    create_table :gmail_receipt_connections, id: :uuid do |t|
      t.references :family, null: false, type: :uuid, foreign_key: true
      t.references :user, null: false, type: :uuid, foreign_key: true, index: { unique: true }
      t.string :mailbox_email, null: false
      t.text :refresh_token, null: false
      t.datetime :last_synced_at
      t.string :last_error_code
      t.timestamps
    end
    add_column :receipts, :source_key, :string
    add_index :receipts, [ :family_id, :source_key ], unique: true,
      where: "source_key IS NOT NULL", name: "index_receipts_on_family_and_source_key"
  end
end
