class TaxDocumentsController < ApplicationController
  include FinancialYearSelectable

  before_action :require_non_guest!

  def index
    @financial_year = selected_financial_year
    @entities = Current.family.financial_entities.order(:name)
    @tags = Current.family.tags.alphabetically.load
    @entity = @entities.find(params[:financial_entity_id]) if params[:financial_entity_id].present?
    @tag = @tags.find { |tag| tag.id.to_s == params[:tag_id].to_s } if params[:tag_id].present?
    raise ActiveRecord::RecordNotFound if params[:tag_id].present? && !@tag
    @category_code = params[:tax_category_code].presence
    raise ActionController::BadRequest, "Invalid tax evidence category" if
      @category_code && @category_code != "unclassified" && !TaxCategory.valid?(@category_code)

    scope = visible_documents.where(financial_year: @financial_year)
    scope = scope.where(financial_entity_id: @entity.id) if @entity
    scope = scope.tagged_with(@tag.id) if @tag
    scope = scope.where(tax_category_code: @category_code == "unclassified" ? nil : @category_code) if @category_code
    @pagy, @documents = pagy(scope.includes(:financial_entity, :tags, file_attachment: :blob).order(created_at: :desc), limit: 20)
    @breadcrumbs = [ [ t("breadcrumbs.home"), root_path ], [ t("sure_family.tax_evidence.title"), tax_evidence_path ],
      [ t("sure_family.tax_documents.title"), nil ] ]
  end

  def create
    document = Current.family.tax_documents.new(document_params.except(:financial_entity_id, :tag_ids))
    document.user = Current.user
    document.financial_entity = selected_entity
    document.tags = selected_tags if document_params.key?(:tag_ids)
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
    saved = TaxDocument.transaction do
      attributes = document_params.except(:financial_entity_id, :file, :tag_ids)
      attributes[:financial_entity] = selected_entity if document_params.key?(:financial_entity_id)
      document.assign_attributes(attributes)
      document.tags = selected_tags if document_params.key?(:tag_ids)
      raise ActiveRecord::Rollback unless document.save

      true
    end
    if saved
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

    def selected_tags
      Current.family.tags.where(id: Array(document_params[:tag_ids]).reject(&:blank?)).to_a
    end

    def document_params
      params.require(:tax_document).permit(:name, :financial_year, :tax_category_code, :financial_entity_id,
        :document_on, :notes, :file, tag_ids: [])
    end
end
