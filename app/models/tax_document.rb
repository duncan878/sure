class TaxDocument < ApplicationRecord
  MAX_FILE_SIZE = 25.megabytes
  ALLOWED_CONTENT_TYPES = %w[application/pdf image/jpeg image/png image/webp].freeze

  belongs_to :family
  belongs_to :user, optional: true
  belongs_to :financial_entity, optional: true
  has_many :taggings, as: :taggable, dependent: :destroy
  has_many :tags, through: :taggings
  has_one_attached :file

  validates :name, presence: true
  validates :financial_year, numericality: { only_integer: true, greater_than_or_equal_to: 1900, less_than_or_equal_to: 2100 }
  validates :tax_category_code, inclusion: { in: TaxCategory::CODES }, allow_nil: true
  validate :file_is_present_and_supported
  validate :associations_belong_to_family
  validate :tags_belong_to_family

  before_validation { self.tax_category_code = tax_category_code.presence }

  scope :visible_to, ->(user) {
    where(family_id: user.family_id, user_id: user.admin? ? [ user.id, nil ] : user.id)
  }
  scope :tagged_with, ->(tag_id) {
    where(id: Tagging.where(taggable_type: "TaxDocument", tag_id:).select(:taggable_id))
  }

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
    end

    def tags_belong_to_family
      errors.add(:tags, :invalid) if tags.any? { |tag| tag.family_id != family_id }
    end
end
