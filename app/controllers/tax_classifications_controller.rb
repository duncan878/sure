class TaxClassificationsController < ApplicationController
  before_action :require_non_guest!

  def transaction
    transaction = Current.annotatable_entries.where(entryable_type: "Transaction")
      .find_by!(entryable_id: params[:id]).transaction
    code = params[:tax_category_code].presence
    return head :unprocessable_entity unless TaxCategory.valid?(code)

    attributes = { tax_category_code: code }
    attributes[:deductible_use_percentage] = params[:deductible_use_percentage].presence if params.key?(:deductible_use_percentage)
    return head :unprocessable_entity unless transaction.update(attributes)

    redirect_back_or_to transaction_path(transaction.entry), notice: t("sure_family.tax.saved"), status: :see_other
  end
end
