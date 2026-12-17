class GmailReceiptConnection < ApplicationRecord
  include Encryptable

  if encryption_ready?
    encrypts :refresh_token
    encrypts :mailbox_email
  end

  belongs_to :family
  belongs_to :user

  validates :mailbox_email, presence: true, format: { with: URI::MailTo::EMAIL_REGEXP }
  validates :refresh_token, presence: true
  validate :encrypted_storage_available
  validate :user_belongs_to_family

  def self.configured?
    %w[GMAIL_CLIENT_ID GMAIL_CLIENT_SECRET GMAIL_REDIRECT_URI].all? { |key| ENV[key].present? } &&
      encryption_ready? && !ActiveRecordEncryptionConfig.using_known_compromised_secret_key_base?
  end

  private

    def encrypted_storage_available
      unless self.class.encryption_ready? && !ActiveRecordEncryptionConfig.using_known_compromised_secret_key_base?
        errors.add(:refresh_token, "cannot be stored securely on this site")
      end
    end

    def user_belongs_to_family
      errors.add(:user, :invalid) if user && user.family_id != family_id
    end
end
