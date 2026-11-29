class FinancialEntity < ApplicationRecord
  KINDS = %w[personal business trust smsf household].freeze
  LEGAL_OWNER_KINDS = %w[personal trust smsf].freeze

  belongs_to :family
  has_many :accounts, dependent: :nullify
  has_many :owned_accounts, class_name: "Account", foreign_key: :owner_financial_entity_id, dependent: :nullify
  has_many :transactions, dependent: :nullify
  has_many :receipts, dependent: :nullify
  has_many :property_ownership_periods, dependent: :restrict_with_error

  validates :name, presence: true, uniqueness: { scope: :family_id }
  validates :kind, inclusion: { in: KINDS }
  validate :kind_remains_legal_owner, if: :will_save_change_to_kind?

  private

    def kind_remains_legal_owner
      if property_ownership_periods.exists? && !LEGAL_OWNER_KINDS.include?(kind)
        errors.add(:kind, :invalid)
      end
    end
end
