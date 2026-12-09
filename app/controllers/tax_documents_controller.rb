class TaxDocumentsController < ApplicationController
  include FinancialYearSelectable

  before_action :require_non_guest!

  def index
    @financial_year = selected_financial_year
    @entities = Current.family.financial_entities.order(:name)
    @entity = @entities.find(params[:financial_entity_id]) if params[:financial_entity_id].present?
    @category_code = params[:tax_category_code].presence
    raise ActionController::BadRequest, "Invalid tax evidence category" if
      @category_code && @category_code != "unclassified" && !TaxCategory.valid?(@category_code)

    scope = visible_documents.where(financial_year: @financial_year)
    scope = scope.where(financial_entity_id: @entity.id) if @entity
    scope = scope.where(tax_category_code: @category_code == "unclassified" ? nil : @category_code) if @category_code
    @pagy, @documents = pagy(scope.includes(:financial_entity, file_attachment: :blob).order(created_at: :desc), limit: 20)
    @breadcrumbs = [ [ t("breadcrumbs.home"), root_path ], [ t("sure_family.tax_evidence.title"), tax_evidence_path ],
      [ t("sure_family.tax_documents.title"), nil ] ]
  end

  def create
    document = Current.family.tax_documents.new(document_params.except(:financial_entity_id))
    document.user = Current.user
    document.financial_entity = selected_entity
    document.name = document.file.filename.to_s if document.name.blank? && document.file.attached?

    if document.save
      redirect_to tax_documents_path(financial_year: document.financial_year, anchor: "tax-document-#{document.id}"),
        notice: t("sure_family.tax_documents.saved"), status: :see_other
    else
      redirect_to tax_documents_path, alert: document.errors.full_messages.to_sentence, status: :see_other
    end
  end

  def update
    document = visible_documents.find(params[:id])
    if document.update(document_params.except(:financial_entity_id, :file).merge(financial_entity: selected_entity))
      redirect_to tax_documents_path(financial_year: document.financial_year, anchor: "tax-document-#{document.id}"),
        notice: t("sure_family.tax_documents.updated"), status: :see_other
    else
      redirect_to tax_documents_path(financial_year: document.financial_year),
        alert: document.errors.full_messages.to_sentence, status: :see_other
    end
  end

  def download
    document = visible_documents.with_attached_file.find(params[:id])
    send_data document.file.download, filename: document.file.filename.to_s,
      type: document.file.blob.content_type, disposition: :attachment
  end

  private

    def visible_documents
      Current.family.tax_documents.visible_to(Current.user)
    end

    def selected_entity
      id = document_params[:financial_entity_id]
      Current.family.financial_entities.find(id) if id.present?
    end

    def document_params
      params.require(:tax_document).permit(:name, :financial_year, :tax_category_code, :financial_entity_id,
        :document_on, :notes, :file)
    end
end
