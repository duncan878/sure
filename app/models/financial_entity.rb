class FinancialEntity < ApplicationRecord
  KINDS = %w[personal business trust smsf household].freeze

  belongs_to :family
  has_many :accounts, dependent: :nullify
  has_many :transactions, dependent: :nullify
  has_many :receipts, dependent: :nullify

  validates :name, presence: true, uniqueness: { scope: :family_id }
  validates :kind, inclusion: { in: KINDS }
end
