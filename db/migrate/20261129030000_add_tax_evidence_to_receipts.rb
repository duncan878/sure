class AddTaxEvidenceToReceipts < ActiveRecord::Migration[8.1]
  def change
    add_column :receipts, :gst_shown_amount_aud, :decimal, precision: 19, scale: 4
    add_column :receipts, :suggested_gst_amount_aud, :decimal, precision: 19, scale: 4
    add_column :receipts, :deductible_use_percentage, :decimal, precision: 5, scale: 2

    add_check_constraint :receipts,
      "gst_shown_amount_aud IS NULL OR (gst_shown_amount_aud >= 0 AND gst_shown_amount_aud < 1000000000000)",
      name: "chk_receipts_gst_shown_amount_aud"
    add_check_constraint :receipts,
      "deductible_use_percentage IS NULL OR (deductible_use_percentage >= 0 AND deductible_use_percentage <= 100)",
      name: "chk_receipts_deductible_use_percentage"
  end
end
