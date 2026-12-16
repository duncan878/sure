class Rule::ActionExecutor::SetTransactionTaxCategory < Rule::ActionExecutor
  def label
    I18n.t("rule.actions.set_transaction_tax_category.label")
  end

  def type
    "select"
  end

  def options
    TaxCategory::CODES.map { |code| [ TaxCategory.label(code), code ] }
  end

  def option_for(value)
    [ I18n.t("rule.actions.set_transaction_tax_category.unavailable"), value ] if value.present?
  end

  def claimed_attributes
    [ :tax_category_code ]
  end

  def actionable?(value)
    value.present? && TaxCategory.valid?(value)
  end

  def execute(transaction_scope, value: nil, ignore_attribute_locks: false, rule_run: nil)
    return 0 unless actionable?(value)

    scope = transaction_scope
    unless ignore_attribute_locks
      scope = scope.where(tax_category_code: nil).enrichable(:tax_category_code)
    end

    count_modified_resources(scope) do |transaction|
      transaction.enrich_attribute(:tax_category_code, value, source: "rule", ignore_locks: ignore_attribute_locks)
    end
  end
end
