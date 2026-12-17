class ReceiptsController < ApplicationController
  include FinancialYearSelectable

  before_action :require_non_guest!

  def index
    @receipt_query = params[:receipt_query].to_s.strip.first(100)
    @transaction_query = params[:transaction_query].to_s.strip.first(100)
    @entity_filter_id = params[:entity_id].to_s.presence
    @tag_filter_id = params[:tag_id].to_s.presence
    @property_filter_id = params[:property_account_id].to_s.presence
    @receipt_filter_id = params[:receipt_id].to_s.presence
    @duplicate_of_id = params[:duplicate_of].to_s.presence
    @duplicate_of = owned_receipts.with_attached_file.find_by(id: @duplicate_of_id) if @duplicate_of_id
    @financial_year = selected_financial_year if params[:financial_year].present?
    requested_tax_category = params[:new_tax_category_code].to_s
    @new_tax_category_code = requested_tax_category if TaxCategory::CODES.include?(requested_tax_category)
    current_year = Date.current.month >= 7 ? Date.current.year : Date.current.year - 1
    years = ((current_year - 10)..(current_year + 1)).to_a
    years << @financial_year if @financial_year && !years.include?(@financial_year)
    @financial_year_options = years.sort.reverse.map do |year|
      [ t("sure_family.receipts.financial_year_option", start: year, end: year + 1), year ]
    end
    @return_query_params = receipts_return_params
    receipts = searched_receipts.includes(:financial_entity, :category, :property_account, :tags,
      { matched_transaction: [ :financial_entity, :category, :tags, { entry: { account: :financial_entity } } ] },
      file_attachment: :blob).order(created_at: :desc)
    per_page = safe_per_page(20)
    @unmatched_pagy, @unmatched_receipts = pagy(receipts.unmatched, limit: per_page, page_param: :unmatched_page)
    @matched_pagy, @matched_receipts = pagy(receipts.where.not(transaction_id: nil), limit: per_page, page_param: :matched_page)
    @duplicate_counts = Receipt::PotentialDuplicates.counts_for(
      receipts: @unmatched_receipts + @matched_receipts, visible_scope: owned_receipts
    )
    matched_ids = @matched_receipts.map(&:id)
    @reconciled_receipt_ids = if matched_ids.empty?
      Set.new
    else
      Current.family.transactions
        .where("transactions.extra #>> '{receipt_reconciliation,receipt_id}' IN (?)", matched_ids)
        .pluck(Arel.sql("transactions.extra #>> '{receipt_reconciliation,receipt_id}'"))
        .to_set
    end
    @entities = Current.family.financial_entities.order(:name)
    @new_entity_id = @entities.find_by(id: @entity_filter_id)&.id
    @property_accounts = Current.user.accessible_accounts.where(accountable_type: "Property").order(:name).load
    displayed_receipts = @unmatched_receipts + @matched_receipts
    accessible_property_ids = @property_accounts.map(&:id).to_set
    property_ids = displayed_receipts.filter_map(&:property_account_id).uniq & accessible_property_ids.to_a
    periods_by_property = Current.family.property_ownership_periods.where(property_account_id: property_ids)
      .includes(:financial_entity).group_by(&:property_account_id)
    @property_ownership_splits = displayed_receipts.each_with_object({}) do |receipt, splits|
      next unless accessible_property_ids.include?(receipt.property_account_id)

      splits[receipt.id] = Receipt::PropertyOwnershipSplit.call(
        receipt, periods: periods_by_property.fetch(receipt.property_account_id, []))
    end
    @categories = Current.family.categories.alphabetically_by_hierarchy.load
    @tags = Current.family.tags.alphabetically.load
    @tax_review_tag = @tags.find { |tag| tag.name == "Tax: Review" }
    @tax_reviewed_tag = @tags.find { |tag| tag.name == "Tax: Reviewed" }
    @transactions = @transaction_query.present? ? matching_transactions.load : []
    @gmail_receipt_connection = Current.user.gmail_receipt_connection
    @suggested_transactions = @unmatched_receipts.index_with do |receipt|
      Receipt::MatchSuggester.call(receipt, Current.annotatable_entries)
    end
    @activity_suggestions = @unmatched_receipts.index_with do |receipt|
      Receipt::ActivitySuggester.call(receipt, user: Current.user)
    end
    render layout: "settings"
  end

  def create
    attributes = receipt_params.except(:financial_entity_id, :category_id, :property_account_id, :tag_ids)
    camera_file = attributes.delete(:camera_file)
    attributes[:file] = camera_file if camera_file.present?
    receipt = Current.family.receipts.new(attributes)
    receipt.user = Current.user
    receipt.name = receipt.file.filename.to_s if receipt.name.blank? && receipt.file.attached?
    receipt.financial_entity = selected_entity
    receipt.category = selected_category
    receipt.property_account = selected_property_account
    receipt.tags = selected_tags if receipt_params.key?(:tag_ids)
    receipt.extraction_status = "pending"
    if receipt.save
      auto_matched = Receipt::AutoMatcher.call(receipt, entries: Current.annotatable_entries, user: Current.user)
      ExtractReceiptDetailsJob.perform_later(receipt)
      redirect_to receipts_path(receipt_id: receipt.id, anchor: "receipt-#{receipt.id}"),
        notice: t("sure_family.receipts.#{auto_matched ? 'auto_matched' : 'saved'}"), status: :see_other
    else
      redirect_to receipts_path, alert: receipt.errors.full_messages.to_sentence, status: :see_other
    end
  end

  def update
    receipt = owned_receipts.find(params[:id])
    if params[:receipt].present?
      if params.dig(:receipt, :accept_activity_suggestion) == "1"
        suggestion = Receipt::ActivitySuggester.call(receipt, user: Current.user)
        return redirect_to receipts_return_path, alert: t("sure_family.receipts.activity_suggestion_unavailable"), status: :see_other unless suggestion

        attributes = {
          financial_entity: suggestion.financial_entity,
          category: suggestion.category,
          tax_category_code: suggestion.tax_category_code
        }.compact
        if receipt.update_details_and_activity(attributes, user: Current.user)
          return redirect_to receipts_return_path, notice: t("sure_family.receipts.activity_suggestion_saved"), status: :see_other
        end
        return redirect_to receipts_return_path, alert: receipt.errors.full_messages.to_sentence, status: :see_other
      end

      if params.dig(:receipt, :accept_suggestions) == "1"
        if receipt.accept_extraction_suggestions
          auto_matched = Receipt::AutoMatcher.call(receipt, entries: Current.annotatable_entries, user: Current.user)
          notice = auto_matched ? "auto_matched" : "details_saved"
          return redirect_to receipts_return_path, notice: t("sure_family.receipts.#{notice}"), status: :see_other
        end
        return redirect_to receipts_return_path, alert: receipt.errors.full_messages.to_sentence, status: :see_other
      end

      attributes = {}
      attributes[:financial_entity] = selected_entity if receipt_params.key?(:financial_entity_id)
      attributes[:category] = selected_category if receipt_params.key?(:category_id)
      attributes[:property_account] = selected_property_account if receipt_params.key?(:property_account_id)
      attributes.merge!(receipt_params.slice(:name, :purchased_on, :notes, :recorded_amount, :amount_currency,
        :gst_shown_amount_aud, :deductible_use_percentage, :tax_category_code, :supplier_abn).to_h.symbolize_keys)
      tags = selected_tags if receipt_params.key?(:tag_ids)
      if receipt.update_details_and_activity(attributes, user: Current.user, tags:)
        match_details_changed = receipt.saved_changes.keys.intersect?(%w[name purchased_on recorded_amount amount_currency])
        auto_matched = match_details_changed && Receipt::AutoMatcher.call(receipt, entries: Current.annotatable_entries, user: Current.user)
        notice = auto_matched ? "auto_matched" : "details_saved"
        return redirect_to receipts_return_path, notice: t("sure_family.receipts.#{notice}"), status: :see_other
      end
      return redirect_to receipts_return_path, alert: receipt.errors.full_messages.to_sentence, status: :see_other
    end

    if receipt.reconciled_manual_expense? || receipt.manual_expense_source?
      key = receipt.manual_expense_source? ? "manual_expense_match_locked" : "reconciled_match_locked"
      return redirect_to receipts_return_path, alert: t("sure_family.receipts.#{key}"), status: :see_other
    end

    transaction = if params[:transaction_id].present?
      Current.annotatable_entries.where(entryable_type: "Transaction").find_by!(entryable_id: params[:transaction_id]).transaction
    end
    if transaction
      receipt.match_to_transaction!(transaction, user: Current.user)
    else
      receipt.update!(matched_transaction: nil)
    end
    redirect_to receipts_return_path,
                notice: t("sure_family.receipts.match_saved"), status: :see_other
  rescue Receipt::ActivityAllocationNotAuthorized
    redirect_to receipts_return_path, alert: t("sure_family.receipts.allocation_update_not_allowed"), status: :see_other
  rescue Receipt::EntityConflict
    redirect_to receipts_return_path, alert: t("sure_family.receipts.entity_match_conflict"), status: :see_other
  rescue Receipt::CategoryConflict
    redirect_to receipts_return_path, alert: t("sure_family.receipts.category_match_conflict"), status: :see_other
  rescue Receipt::TaxCategoryConflict
    redirect_to receipts_return_path, alert: t("sure_family.tax.match_conflict"), status: :see_other
  rescue Receipt::DeductibleUseConflict
    redirect_to receipts_return_path, alert: t("sure_family.receipts.deductible_use_match_conflict"), status: :see_other
  rescue Receipt::PropertyConflict
    redirect_to receipts_return_path, alert: t("sure_family.receipts.property_match_conflict"), status: :see_other
  end

  def extract
    receipt = owned_receipts.find(params[:id])
    receipt.update!(extraction_status: "pending")
    ExtractReceiptDetailsJob.perform_later(receipt)
    redirect_to receipts_return_path, notice: t("sure_family.receipts.extraction_queued"), status: :see_other
  end

  def tax_review
    receipt = owned_receipts.find(params[:id])
    return head :unprocessable_entity unless %w[review reviewed].include?(params[:state])

    review_tag = Current.family.tags.find_by!(name: "Tax: Review")
    reviewed_tag = Current.family.tags.find_by!(name: "Tax: Reviewed")
    target = params[:state] == "reviewed" ? reviewed_tag : review_tag
    receipt.with_lock do
      receipt.tags = receipt.tags.to_a.reject { |tag| tag.id.in?([ review_tag.id, reviewed_tag.id ]) } + [ target ]
    end
    redirect_to receipts_return_path, notice: t("sure_family.receipts.tax_review_#{params[:state]}"), status: :see_other
  end

  def extraction_status
    receipt = owned_receipts.find(params[:id])
    render partial: "receipts/extraction_status", locals: { receipt:, return_query_params: receipts_return_params }
  end

  private

    def owned_receipts
      Current.family.receipts.visible_to(Current.user)
    end

    def searched_receipts
      scope = owned_receipts
      scope = scope.where(id: @receipt_filter_id) if @receipt_filter_id
      scope = Receipt::PotentialDuplicates.same_file_as(scope:, receipt: @duplicate_of) if @duplicate_of_id
      if @entity_filter_id
        entity = Current.family.financial_entities.find_by(id: @entity_filter_id)
        scope = entity ? scope.for_activity_financial_entity(entity.id) : scope.none
      end
      if @tag_filter_id
        tag = Current.family.tags.find_by(id: @tag_filter_id)
        scope = tag ? scope.tagged_with(tag.id) : scope.none
      end
      if @property_filter_id
        property = Current.user.accessible_accounts.where(accountable_type: "Property").find_by(id: @property_filter_id)
        scope = property ? scope.for_property_account(property.id) : scope.none
      end
      scope = scope.for_financial_year(@financial_year, time_zone: Current.family.resolved_time_zone) if @financial_year
      return scope if @receipt_query.blank?

      if @receipt_query.match?(/\A\d{4}-\d{2}-\d{2}\z/)
        date = Date.iso8601(@receipt_query)
        scope.where("receipts.purchased_on = :date OR receipts.suggested_purchased_on = :date", date:)
      else
        pattern = "%#{ActiveRecord::Base.sanitize_sql_like(@receipt_query)}%"
        scope.where("receipts.name ILIKE :pattern OR receipts.notes ILIKE :pattern OR receipts.suggested_name ILIKE :pattern", pattern:)
      end
    rescue Date::Error
      scope.none
    end

    def receipts_return_path
      receipts_path(receipts_return_params)
    end

    def receipts_return_params
      {
        receipt_query: params[:receipt_query].to_s.strip.first(100).presence,
        transaction_query: params[:transaction_query].to_s.strip.first(100).presence,
        entity_id: params[:entity_id].to_s.presence,
        tag_id: params[:tag_id].to_s.presence,
        property_account_id: params[:property_account_id].to_s.presence,
        receipt_id: params[:receipt_id].to_s.presence,
        duplicate_of: params[:duplicate_of].to_s.presence,
        financial_year: params[:financial_year].present? ? selected_financial_year : nil,
        unmatched_page: params[:unmatched_page].to_i.positive? ? params[:unmatched_page].to_i : nil,
        matched_page: params[:matched_page].to_i.positive? ? params[:matched_page].to_i : nil,
        per_page: params[:per_page].present? ? safe_per_page(20) : nil
      }.compact
    end

    def receipt_params
      params.require(:receipt).permit(:name, :purchased_on, :notes, :financial_entity_id, :category_id, :property_account_id, :file, :camera_file, :recorded_amount,
        :amount_currency, :gst_shown_amount_aud, :deductible_use_percentage, :tax_category_code, :supplier_abn, tag_ids: [])
    end

    def selected_tags
      Current.family.tags.where(id: Array(receipt_params[:tag_ids]).reject(&:blank?)).to_a
    end

    def selected_entity
      id = receipt_params[:financial_entity_id]
      Current.family.financial_entities.find(id) if id.present?
    end

    def selected_category
      id = receipt_params[:category_id]
      Current.family.categories.find(id) if id.present?
    end

    def selected_property_account
      id = receipt_params[:property_account_id]
      Current.user.accessible_accounts.where(accountable_type: "Property").find(id) if id.present?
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
