class FinancialEntitiesController < ApplicationController
  before_action :require_non_guest!, except: %i[index show]

  def index
    @entities = Current.family.financial_entities.order(:name)
    @accounts = Current.user.accessible_accounts.order(:name)
    render layout: "settings"
  end

  def show
    @entity = Current.family.financial_entities.find(params[:id])
    year = if params[:financial_year].present?
      Integer(params[:financial_year], exception: false)
    else
      Date.current.month >= 7 ? Date.current.year : Date.current.year - 1
    end
    raise ActionController::BadRequest, "Invalid financial year" unless year&.between?(1900, 2100)

    @report = FinancialEntity::FinancialYearReport.new(entity: @entity, user: Current.user, start_year: year)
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
