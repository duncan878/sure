class FinancialEntity < ApplicationRecord
  KINDS = %w[personal business trust smsf household].freeze
  LEGAL_OWNER_KINDS = %w[personal trust smsf].freeze

  belongs_to :family
  belongs_to :sole_trader_tax_owner, class_name: "FinancialEntity", optional: true
  has_many :accounts, dependent: :nullify
  has_many :owned_accounts, class_name: "Account", foreign_key: :owner_financial_entity_id, dependent: :nullify
  has_many :transactions, dependent: :nullify
  has_many :receipts, dependent: :nullify
  has_many :tax_documents, dependent: :nullify
  has_many :property_ownership_periods, dependent: :restrict_with_error
  has_many :sole_trader_businesses, class_name: "FinancialEntity", foreign_key: :sole_trader_tax_owner_id,
    dependent: :nullify

  validates :name, presence: true, uniqueness: { scope: :family_id }
  validates :kind, inclusion: { in: KINDS }
  validate :kind_remains_legal_owner, if: :will_save_change_to_kind?
  validate :sole_trader_tax_owner_is_personal
  validate :kind_remains_individual_tax_owner, if: :will_save_change_to_kind?

  private

    def kind_remains_legal_owner
      if property_ownership_periods.exists? && !LEGAL_OWNER_KINDS.include?(kind)
        errors.add(:kind, :invalid)
      end
    end

    def sole_trader_tax_owner_is_personal
      return if sole_trader_tax_owner_id.blank?

      unless sole_trader_tax_owner && kind == "business" && sole_trader_tax_owner.kind == "personal" &&
          sole_trader_tax_owner.family_id == family_id
        errors.add(:sole_trader_tax_owner, :invalid)
      end
    end

    def kind_remains_individual_tax_owner
      errors.add(:kind, :invalid) if kind != "personal" && sole_trader_businesses.exists?
    end
end
