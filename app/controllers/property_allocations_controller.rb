class PropertyAllocationsController < ApplicationController
  before_action :require_non_guest!

  def transaction
    transaction = Current.annotatable_entries.where(entryable_type: "Transaction")
      .find_by!(entryable_id: params[:id]).transaction
    property = if params[:property_account_id].present?
      Current.user.accessible_accounts.where(accountable_type: "Property").find(params[:property_account_id])
    end
    return head :unprocessable_entity unless transaction.update(property_account: property)

    redirect_back_or_to transaction_path(transaction.entry),
      notice: t("sure_family.property_ownership.transaction_saved"), status: :see_other
  end
end
