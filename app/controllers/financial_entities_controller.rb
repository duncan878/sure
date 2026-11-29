class FinancialEntitiesController < ApplicationController
  include FinancialYearSelectable

  before_action :require_non_guest!, except: %i[index show]

  def index
    @entities = Current.family.financial_entities.order(:name)
    @entity_tags = FinancialEntity::TagBackfill.entity_tags(Current.family).alphabetically
    @accounts = Current.user.accessible_accounts.order(:name)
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
      params.require(:financial_entity).permit(:name, :kind)
    end
end
