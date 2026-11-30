class Rule::ActionExecutor::SetTransactionFinancialEntity < Rule::ActionExecutor
  def label
    I18n.t("rule.actions.set_transaction_financial_entity.label")
  end

  def type
    "select"
  end

  def options
    family.financial_entities.order(:name).pluck(:name, :id)
  end

  def option_for(value)
    [ I18n.t("rule.actions.set_transaction_financial_entity.unavailable"), value ] if value.present?
  end

  def claimed_attributes
    [ :financial_entity_id ]
  end

  def actionable?(value)
    family.financial_entities.exists?(id: value)
  end

  def execute(transaction_scope, value: nil, ignore_attribute_locks: false, rule_run: nil)
    entity = family.financial_entities.find_by(id: value)
    return 0 unless entity

    scope = transaction_scope
    unless ignore_attribute_locks
      scope = scope.where(financial_entity_id: nil).enrichable(:financial_entity_id)
    end

    count_modified_resources(scope) do |transaction|
      transaction.enrich_attribute(:financial_entity_id, entity.id, source: "rule", ignore_locks: ignore_attribute_locks)
    end
  end
end
