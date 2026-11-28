class FinancialEntity < ApplicationRecord
  KINDS = %w[personal business trust smsf household].freeze

  belongs_to :family
  has_many :accounts, dependent: :nullify
  has_many :owned_accounts, class_name: "Account", foreign_key: :owner_financial_entity_id, dependent: :nullify
  has_many :transactions, dependent: :nullify
  has_many :receipts, dependent: :nullify

  validates :name, presence: true, uniqueness: { scope: :family_id }
  validates :kind, inclusion: { in: KINDS }
end
