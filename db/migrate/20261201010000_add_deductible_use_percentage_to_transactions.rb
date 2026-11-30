class AddDeductibleUsePercentageToTransactions < ActiveRecord::Migration[8.1]
  def up
    add_column :transactions, :deductible_use_percentage, :decimal, precision: 5, scale: 2
    add_check_constraint :transactions,
      "deductible_use_percentage IS NULL OR (deductible_use_percentage >= 0 AND deductible_use_percentage <= 100)",
      name: "chk_transactions_deductible_use_percentage"

    execute <<~SQL
      UPDATE transactions AS transactions
      SET deductible_use_percentage = receipt_uses.percentage
      FROM (
        SELECT transaction_id, MIN(deductible_use_percentage) AS percentage
        FROM receipts
        WHERE transaction_id IS NOT NULL AND deductible_use_percentage IS NOT NULL
        GROUP BY transaction_id
        HAVING COUNT(DISTINCT deductible_use_percentage) = 1
      ) AS receipt_uses
      WHERE transactions.id = receipt_uses.transaction_id
    SQL
  end

  def down
    remove_check_constraint :transactions, name: "chk_transactions_deductible_use_percentage"
    remove_column :transactions, :deductible_use_percentage
  end
end
