class Receipt::ActivitySuggester
  Suggestion = Data.define(:financial_entity, :category, :tax_category_code) do
    def any? = financial_entity.present? || category.present? || tax_category_code.present?
  end

  def self.call(receipt, user:)
    return unless receipt.family_id == user.family_id && receipt.transaction_id.nil?

    name = receipt.suggested_name_available? ? receipt.suggested_name : receipt.name
    return if name.blank? || name.length < 5 || (receipt.file.attached? && name == receipt.file.filename.to_s)

    previous = Receipt.visible_to(user).where.not(id: receipt.id)
      .where("LOWER(receipts.name) = ?", name.downcase)
      .includes(matched_transaction: [ :financial_entity, { entry: { account: :financial_entity } } ])
      .order(created_at: :desc).limit(50).to_a
    return if previous.length < 2

    entity_id = consistent_value(previous) { |prior| prior.activity_financial_entity&.id } unless receipt.financial_entity_id
    category_id = consistent_value(previous, &:activity_category_id) unless receipt.category_id
    tax_code = consistent_value(previous, &:activity_tax_category_code) unless receipt.tax_category_code
    suggestion = Suggestion.new(
      financial_entity: receipt.family.financial_entities.find_by(id: entity_id),
      category: receipt.family.categories.find_by(id: category_id),
      tax_category_code: tax_code
    )
    suggestion if suggestion.any?
  end

  def self.consistent_value(receipts, &block)
    values = receipts.filter_map(&block)
    values.first if values.length >= 2 && values.uniq.one?
  end
  private_class_method :consistent_value
end
