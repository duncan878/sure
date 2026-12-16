class GstReceiptEvidenceController < ApplicationController
  include FinancialYearSelectable

  before_action :require_non_guest!

  def index
    @financial_year = selected_financial_year
    @entity = Current.family.financial_entities.find(params[:financial_entity_id]) if params[:financial_entity_id].present?
    @quarter = params[:quarter].presence
    raise ActionController::BadRequest, "Invalid quarter" if @quarter && !(@quarter == "unconfirmed" || (1..4).map(&:to_s).include?(@quarter))

    @report = Family::GstReceiptEvidenceReport.new(family: Current.family, user: Current.user,
      start_year: @financial_year, entity: @entity)
    @pagy, @receipts = pagy(@report.filtered_receipts(@quarter), limit: 20)
    @breadcrumbs = [ [ t("breadcrumbs.home"), root_path ], [ t("breadcrumbs.reports"), reports_path ],
      [ t("sure_family.tax_evidence.title"), tax_evidence_path(financial_year: @financial_year,
        financial_entity_id: @entity&.id) ], [ t("sure_family.gst_evidence.title"), nil ] ]
  end
end
