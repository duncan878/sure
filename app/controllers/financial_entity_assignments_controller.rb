class FinancialEntityAssignmentsController < ApplicationController
  before_action :require_non_guest!

  def account
    account = Current.user.accessible_accounts.find(params[:id])
    return head :forbidden unless account.permission_for(Current.user).in?([ :owner, :full_control ])

    assignments = { financial_entity: selected_entity }
    assignments[:owner_financial_entity] = selected_owner_entity if params.key?(:owner_financial_entity_id)
    account.update!(assignments)
    redirect_back_or_to financial_entities_path, notice: t("sure_family.entities.assignment_saved"), status: :see_other
  end

  def transaction
    transaction = Current.annotatable_entries.where(entryable_type: "Transaction")
      .find_by!(entryable_id: params[:id]).transaction
    entity = selected_entity
    transaction.with_lock do
      transaction.update!(financial_entity: entity)
      transaction.lock_attr!(:financial_entity_id)
    end
    redirect_back_or_to transactions_path, notice: t("sure_family.entities.assignment_saved"), status: :see_other
  end

  def from_tag
    tag = FinancialEntity::TagBackfill.entity_tags(Current.family).find(params[:tag_id])
    entity = Current.family.financial_entities.find(params[:financial_entity_id])
    result = FinancialEntity::TagBackfill.new(
      user: Current.user, tag:, entity:, annotatable_entries: Current.annotatable_entries
    ).call

    redirect_to financial_entities_path,
      notice: t("sure_family.entities.tag_backfill_result",
        transactions: t("sure_family.entities.tag_backfill_transactions", count: result.transactions),
        receipts: t("sure_family.entities.tag_backfill_receipts", count: result.receipts)) +
        (result.more_remaining ? " " + t("sure_family.entities.tag_backfill_more") : ""),
      status: :see_other
  end

  private

    def selected_entity
      id = params[:financial_entity_id]
      Current.family.financial_entities.find(id) if id.present?
    end

    def selected_owner_entity
      id = params[:owner_financial_entity_id]
      Current.family.financial_entities.find(id) if id.present?
    end
end
