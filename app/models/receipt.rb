class Receipt < ApplicationRecord
  MAX_FILE_SIZE = 10.megabytes
  ALLOWED_CONTENT_TYPES = Transaction::ALLOWED_CONTENT_TYPES

  belongs_to :family
  belongs_to :user, optional: true
  belongs_to :financial_entity, optional: true
  belongs_to :matched_transaction, class_name: "Transaction", foreign_key: :transaction_id, optional: true, inverse_of: :receipts
  has_one_attached :file

  validates :name, presence: true
  validate :file_is_present_and_supported
  validate :associations_belong_to_family

  scope :unmatched, -> { where(transaction_id: nil) }

  private

    def file_is_present_and_supported
      unless file.attached?
        errors.add(:file, :blank)
        return
      end

      errors.add(:file, :too_large) if file.blob.byte_size > MAX_FILE_SIZE
      errors.add(:file, :invalid) unless ALLOWED_CONTENT_TYPES.include?(file.blob.content_type)
    end

    def associations_belong_to_family
      errors.add(:user, :invalid) if user && user.family_id != family_id
      errors.add(:financial_entity, :invalid) if financial_entity && financial_entity.family_id != family_id
      return unless matched_transaction

      errors.add(:matched_transaction, :invalid) if matched_transaction.entry&.account&.family_id != family_id
    end
end
