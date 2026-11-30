class FinancialEntitiesController < ApplicationController
  include FinancialYearSelectable

  before_action :require_non_guest!, except: %i[index show]

  def index
    @entities = Current.family.financial_entities.includes(:sole_trader_tax_owner).order(:name).load
    @personal_entities = @entities.select { |entity| entity.kind == "personal" }
    @entity_tags = FinancialEntity::TagBackfill.entity_tags(Current.family).alphabetically
    @accounts = Current.user.accessible_accounts.order(:name)
    @property_accounts = @accounts.select { |account| account.accountable_type == "Property" }
    @legal_owner_entities = @entities.select { |entity| FinancialEntity::LEGAL_OWNER_KINDS.include?(entity.kind) }
    periods_by_property = Current.family.property_ownership_periods
      .where(property_account_id: @property_accounts.map(&:id)).includes(:financial_entity)
      .order(start_on: :desc).group_by(&:property_account_id)
    @property_ownership_rows = @property_accounts.map do |account|
      periods = periods_by_property.fetch(account.id, [])
      { account:, periods:, current_share_bps: PropertyOwnershipPeriod.total_share_bps_on(periods, Date.current),
        editable: AccountPolicy.new(Current.user, account).permits?(:write) }
    end
    render layout: "settings"
  end

  def show
    @entity = Current.family.financial_entities.find(params[:id])
    @report = FinancialEntity::FinancialYearReport.new(entity: @entity, user: Current.user, start_year: selected_financial_year)
    @owned_accounts = Current.user.accessible_accounts.where(owner_financial_entity_id: @entity.id).order(:name)
    render layout: "settings"
  end

  def create
    entity = Current.family.financial_entities.new(entity_params)
    if entity.save
      redirect_to financial_entities_path, notice: t("sure_family.entities.created")
    else
      redirect_to financial_entities_path, alert: entity.errors.full_messages.to_sentence
    end
  end

  def update
    entity = Current.family.financial_entities.find(params[:id])
    if entity.update(entity_params)
      redirect_to financial_entities_path, notice: t("sure_family.entities.updated")
    else
      redirect_to financial_entities_path, alert: entity.errors.full_messages.to_sentence
    end
  end

  private

    def entity_params
      params.require(:financial_entity).permit(:name, :kind, :sole_trader_tax_owner_id)
    end
end
