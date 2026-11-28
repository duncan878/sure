class ReceiptsController < ApplicationController
  before_action :require_non_guest!

  def index
    receipts = owned_receipts.includes(:financial_entity, file_attachment: :blob).order(created_at: :desc)
    @unmatched_receipts, @matched_receipts = receipts.partition { |receipt| receipt.transaction_id.nil? }
    @entities = Current.family.financial_entities.order(:name)
    @transaction_query = params[:transaction_query].to_s.strip.first(100)
    @transactions = matching_transactions.load
    render layout: "settings"
  end

  def create
    receipt = Current.family.receipts.new(receipt_params.except(:financial_entity_id))
    receipt.user = Current.user
    receipt.name = receipt.file.filename.to_s if receipt.name.blank? && receipt.file.attached?
    receipt.financial_entity = selected_entity
    if receipt.save
      redirect_to receipts_path, notice: t("sure_family.receipts.saved"), status: :see_other
    else
      redirect_to receipts_path, alert: receipt.errors.full_messages.to_sentence, status: :see_other
    end
  end

  def update
    receipt = owned_receipts.find(params[:id])
    if params[:receipt].present?
      receipt.update!(financial_entity: selected_entity)
      return redirect_to receipts_path, notice: t("sure_family.entities.assignment_saved"), status: :see_other
    end

    transaction = if params[:transaction_id].present?
      Current.annotatable_entries.where(entryable_type: "Transaction").find_by!(entryable_id: params[:transaction_id]).transaction
    end
    receipt.update!(matched_transaction: transaction)
    redirect_to receipts_path(transaction_query: params[:transaction_query].presence),
                notice: t("sure_family.receipts.match_saved"), status: :see_other
  end

  private

    def owned_receipts
      receipts = Current.family.receipts.where(user: Current.user)
      Current.user.admin? ? receipts.or(Current.family.receipts.where(user_id: nil)) : receipts
    end

    def receipt_params
      params.require(:receipt).permit(:name, :purchased_on, :notes, :financial_entity_id, :file)
    end

    def selected_entity
      id = receipt_params[:financial_entity_id]
      Current.family.financial_entities.find(id) if id.present?
    end

    def matching_transactions
      scope = Current.annotatable_entries.where(entryable_type: "Transaction")
      if @transaction_query.present?
        if @transaction_query.match?(/\A\d{4}-\d{2}-\d{2}\z/)
          scope = scope.where(date: Date.iso8601(@transaction_query))
        else
          pattern = "%#{ActiveRecord::Base.sanitize_sql_like(@transaction_query)}%"
          scope = scope.where("entries.name ILIKE :pattern OR accounts.name ILIKE :pattern", pattern:)
        end
      end
      scope.includes(:account).order(date: :desc).limit(100)
    rescue Date::Error
      scope.none
    end
end
