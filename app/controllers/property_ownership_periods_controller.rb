class PropertyOwnershipPeriodsController < ApplicationController
  before_action :require_non_guest!

  def create
    property = accessible_property(period_params[:property_account_id])
    return head :forbidden unless AccountPolicy.new(Current.user, property).permits?(:write)

    period = Current.family.property_ownership_periods.new(property_account: property)
    assign_details(period)
    period.save_with_account_lock!
    redirect_to financial_entities_path(anchor: "property-ownership"), notice: t("sure_family.property_ownership.saved"), status: :see_other
  rescue ActiveRecord::RecordInvalid => error
    redirect_to financial_entities_path(anchor: "property-ownership"), alert: error.record.errors.full_messages.to_sentence, status: :see_other
  end

  def update
    period = Current.family.property_ownership_periods.find(params[:id])
    property = accessible_property(period.property_account_id)
    return head :forbidden unless AccountPolicy.new(Current.user, property).permits?(:write)

    assign_details(period)
    period.save_with_account_lock!
    redirect_to financial_entities_path(anchor: "property-ownership"), notice: t("sure_family.property_ownership.saved"), status: :see_other
  rescue ActiveRecord::RecordInvalid => error
    redirect_to financial_entities_path(anchor: "property-ownership"), alert: error.record.errors.full_messages.to_sentence, status: :see_other
  end

  def destroy
    period = Current.family.property_ownership_periods.find(params[:id])
    property = accessible_property(period.property_account_id)
    return head :forbidden unless AccountPolicy.new(Current.user, property).permits?(:write)

    period.destroy_with_account_lock!
    redirect_to financial_entities_path(anchor: "property-ownership"), notice: t("sure_family.property_ownership.removed"), status: :see_other
  end

  private

    def accessible_property(id)
      Current.user.accessible_accounts.where(accountable_type: "Property").find(id)
    end

    def period_params
      params.require(:property_ownership_period).permit(:property_account_id, :financial_entity_id,
        :share_percent, :start_on, :end_on, :source_ref)
    end

    def assign_details(period)
      details = period_params.except(:property_account_id, :financial_entity_id, :share_percent)
      period.assign_attributes(details)
      period.financial_entity = Current.family.financial_entities.where(kind: FinancialEntity::LEGAL_OWNER_KINDS)
        .find_by(id: period_params[:financial_entity_id])
      period.share_percent = period_params[:share_percent]
    end
end
