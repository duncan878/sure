class ReceiptBankReconciliationsController < ApplicationController
  before_action :require_non_guest!
  before_action :set_receipt

  def new
    @reconciliation = Receipt::BankReconciliation.new(receipt: @receipt, user: Current.user)
    unless @reconciliation.eligible?
      return redirect_to receipts_path, alert: t("sure_family.receipts.bank_reconciliation_unavailable")
    end

    @source_entry = @receipt.matched_transaction.entry
    @candidates = @reconciliation.candidates
  end

  def create
    fields = params.require(:bank_reconciliation).permit(:target_entry_id, :confirmed)
    unless fields[:confirmed] == "1"
      return redirect_to new_receipt_bank_reconciliation_path(@receipt), alert: t("sure_family.receipts.confirm_bank_match")
    end

    target_entry = Current.annotatable_entries.where(entryable_type: "Transaction").find(fields[:target_entry_id])
    Receipt::BankReconciliation.new(receipt: @receipt, user: Current.user).reconcile!(target_entry)
    redirect_to transaction_path(target_entry), notice: t("sure_family.receipts.bank_reconciliation_saved"), status: :see_other
  rescue Receipt::BankReconciliation::ConflictingAllocation
    redirect_to new_receipt_bank_reconciliation_path(@receipt), alert: t("sure_family.receipts.bank_reconciliation_conflict"), status: :see_other
  rescue Receipt::BankReconciliation::NotEligible
    redirect_to receipts_path, alert: t("sure_family.receipts.bank_reconciliation_unavailable"), status: :see_other
  end

  private

    def set_receipt
      receipts = Current.family.receipts.where(user: Current.user)
      receipts = receipts.or(Current.family.receipts.where(user_id: nil)) if Current.user.admin?
      @receipt = receipts.find(params[:receipt_id])
    end
end
