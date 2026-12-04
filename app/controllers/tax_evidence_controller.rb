class TaxEvidenceController < ApplicationController
  include FinancialYearSelectable

  before_action :require_non_guest!

  def index
    @financial_year = selected_financial_year
    @entity = Current.family.financial_entities.find(params[:financial_entity_id]) if params[:financial_entity_id].present?
    @tag = Current.family.tags.find(params[:tag_id]) if params[:tag_id].present?
    @category_code = params[:tax_category_code].presence
    @receipt_review_only = params[:receipt_review] == "needs_details"
    raise ActionController::BadRequest, "Invalid tax evidence category" if
      @category_code && @category_code != "unclassified" && !TaxCategory.valid?(@category_code)

    @report = Family::TaxEvidenceReport.new(family: Current.family, user: Current.user,
      start_year: @financial_year, entity: @entity, tag: @tag)
    @transaction_pagy, @transactions = pagy(@report.filtered_transactions(@category_code),
      limit: 20, page_param: :transaction_page)
    @receipt_review_count = @report.filtered_unmatched_receipts(@category_code, needs_details: true).count
    @receipt_pagy, @receipts = pagy(@report.filtered_unmatched_receipts(@category_code, needs_details: @receipt_review_only),
      limit: 20, page_param: :receipt_page)
    @property_report = Family::PropertyEvidenceReport.new(family: Current.family, user: Current.user,
      start_year: @financial_year, entity: @entity, code: @category_code, tag: @tag)
    @property_pagy, @property_records = pagy_array(@property_report.visible_records,
      limit: 20, page_param: :property_page)
    @breadcrumbs = [ [ t("breadcrumbs.home"), root_path ], [ t("breadcrumbs.reports"), reports_path ],
      [ t("sure_family.tax_evidence.title"), nil ] ]
  end
end
