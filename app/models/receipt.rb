class Receipt < ApplicationRecord
  class AlreadyMatched < StandardError; end
  class ActivityAllocationNotAuthorized < StandardError; end
  class EntityConflict < StandardError; end
  class CategoryConflict < StandardError; end
  class TaxCategoryConflict < StandardError; end
  class DeductibleUseConflict < StandardError; end
  class PropertyConflict < StandardError; end

  MAX_FILE_SIZE = 10.megabytes
  ALLOWED_CONTENT_TYPES = Transaction::ALLOWED_CONTENT_TYPES

  belongs_to :family
  belongs_to :user, optional: true
  belongs_to :financial_entity, optional: true
  belongs_to :category, optional: true
  belongs_to :property_account, class_name: "Account", optional: true
  belongs_to :matched_transaction, class_name: "Transaction", foreign_key: :transaction_id, optional: true, inverse_of: :receipts
  has_many :taggings, as: :taggable, dependent: :destroy
  has_many :tags, through: :taggings
  has_one_attached :file

  before_validation :normalize_amount_currency
  before_validation :normalize_tax_category_code
  before_validation :normalize_supplier_abn

  validates :name, presence: true
  validates :recorded_amount, numericality: { greater_than: 0, less_than: 1_000_000_000_000 }, allow_nil: true
  validates :gst_shown_amount_aud, numericality: { greater_than_or_equal_to: 0, less_than: 1_000_000_000_000 }, allow_nil: true
  validates :deductible_use_percentage, numericality: { greater_than_or_equal_to: 0, less_than_or_equal_to: 100 }, allow_nil: true
  validates :tax_category_code, inclusion: { in: TaxCategory::CODES }, allow_nil: true
  validates :source_key, format: { with: /\Agmail:[0-9a-f]{64}\z/ }, allow_nil: true
  validate :supplier_abn_has_valid_checksum
  validate :amount_currency_is_supported
  validate :gst_does_not_exceed_aud_total
  validate :file_is_present_and_supported
  validate :associations_belong_to_family
  validate :tags_belong_to_family

  scope :unmatched, -> { where(transaction_id: nil) }
  scope :missing_tax_evidence_details, -> {
    where("receipts.purchased_on IS NULL OR receipts.recorded_amount IS NULL OR receipts.tax_category_code IS NULL OR receipts.financial_entity_id IS NULL")
  }
  scope :visible_to, ->(user) {
    where(family_id: user.family_id, user_id: user.admin? ? [ user.id, nil ] : user.id)
  }
  scope :for_activity_financial_entity, ->(entity_id) {
    joins("LEFT JOIN transactions receipt_transactions ON receipt_transactions.id = receipts.transaction_id")
      .joins("LEFT JOIN entries receipt_entries ON receipt_entries.entryable_type = 'Transaction' AND receipt_entries.entryable_id = receipt_transactions.id")
      .joins("LEFT JOIN accounts receipt_accounts ON receipt_accounts.id = receipt_entries.account_id")
      .where(<<~SQL.squish, entity_id:)
        CASE WHEN receipts.transaction_id IS NULL THEN receipts.financial_entity_id
        ELSE COALESCE(receipt_transactions.financial_entity_id, receipt_accounts.financial_entity_id) END = :entity_id
      SQL
  }
  scope :tagged_with, ->(tag_id) {
    where(id: Tagging.where(taggable_type: "Receipt", tag_id:).select(:taggable_id))
  }
  scope :for_property_account, ->(account_id) { where(property_account_id: account_id) }
  scope :for_financial_year, ->(start_year, time_zone: Time.zone) {
    start_date = Date.new(start_year, 7, 1)
    end_date = Date.new(start_year + 1, 7, 1)
    start_time = time_zone.local(start_year, 7, 1).utc
    end_time = time_zone.local(start_year + 1, 7, 1).utc

    where(<<~SQL.squish, start_date:, end_date:, start_time:, end_time:)
      (COALESCE(receipts.purchased_on, receipts.suggested_purchased_on) >= :start_date
        AND COALESCE(receipts.purchased_on, receipts.suggested_purchased_on) < :end_date)
      OR (receipts.purchased_on IS NULL AND receipts.suggested_purchased_on IS NULL
        AND receipts.created_at >= :start_time AND receipts.created_at < :end_time)
    SQL
  }

  def activity_financial_entity
    matched_transaction ? matched_transaction.effective_financial_entity : financial_entity
  end

  def activity_category
    matched_transaction ? matched_transaction.category : category
  end

  def activity_category_id
    matched_transaction ? matched_transaction.category_id : category_id
  end

  def activity_tax_category_code
    matched_transaction ? matched_transaction.tax_category_code : tax_category_code
  end

  def activity_deductible_use_percentage
    matched_transaction&.deductible_use_percentage || deductible_use_percentage
  end

  def activity_financial_entity_override_id
    matched_transaction ? matched_transaction.financial_entity_id : financial_entity_id
  end

  def financial_year_date
    purchased_on || suggested_purchased_on || family.local_date(created_at)
  end

  def missing_tax_evidence_details
    [
      (:purchase_date if purchased_on.nil?),
      (:amount if recorded_amount.nil?),
      (:tax_category if tax_category_code.nil?),
      (:activity_entity if financial_entity_id.nil?)
    ].compact
  end

  def financial_year_start
    date = financial_year_date
    date.month >= 7 ? date.year : date.year - 1
  end

  def manual_expense_source?
    matched_transaction&.extra&.dig("created_from_receipt_id") == id
  end

  def suggested_name_available?
    suggested_name.present? && file.attached? && name == file.filename.to_s
  end

  def unconfirmed_extraction_suggestions?
    suggested_name_available? || (purchased_on.nil? && suggested_purchased_on.present?) ||
      (recorded_amount.nil? && suggested_amount.present?) ||
      (gst_shown_amount_aud.nil? && suggested_gst_amount_aud.present?) ||
      (supplier_abn.nil? && suggested_supplier_abn.present?)
  end

  def accept_extraction_suggestions
    update(
      name: suggested_name_available? ? suggested_name : name,
      purchased_on: purchased_on || suggested_purchased_on,
      recorded_amount: recorded_amount || suggested_amount,
      gst_shown_amount_aud: gst_shown_amount_aud || suggested_gst_amount_aud,
      supplier_abn: supplier_abn || suggested_supplier_abn
    )
  end

  def reconciled_manual_expense?
    Transaction.joins(entry: :account).where(accounts: { family_id: family_id })
      .where("transactions.extra @> ?::jsonb", { receipt_reconciliation: { receipt_id: id } }.to_json)
      .exists?
  end

  def create_manual_expense(entry)
    with_lock do
      raise AlreadyMatched if matched_transaction

      unless entry.entryable.is_a?(Transaction) && entry.account&.family_id == family_id && entry.amount&.positive?
        entry.errors.add(:base, :invalid)
        next false
      end

      entry.entryable.financial_entity = financial_entity
      entry.entryable.tax_category_code = tax_category_code
      entry.entryable.deductible_use_percentage = deductible_use_percentage
      receipt_tag_ids = family.tags.where(id: tag_ids).pluck(:id)
      entry.entryable.tag_ids = (entry.entryable.tag_ids + receipt_tag_ids).uniq
      entry.entryable.extra = (entry.entryable.extra || {}).merge("created_from_receipt_id" => id)
      if entry.save
        update!(matched_transaction: entry.transaction)
        true
      else
        false
      end
    end
  end

  def update_details_and_activity(attributes, user:, tags: nil)
    attributes[:tax_category_code] = attributes[:tax_category_code].presence if attributes.key?(:tax_category_code)
    with_lock do
      transaction = matched_transaction if attributes.keys.intersect?([ :financial_entity, :category, :tax_category_code, :deductible_use_percentage ])
      transaction.lock! if transaction
      activity_entity_changed = transaction && attributes.key?(:financial_entity) &&
        attributes[:financial_entity]&.id != transaction.financial_entity_id
      activity_category_changed = transaction && attributes.key?(:category) && attributes[:category]&.id != transaction.category_id
      activity_tax_category_changed = transaction && attributes.key?(:tax_category_code) &&
        attributes[:tax_category_code] != transaction.tax_category_code
      activity_deductible_use_changed = transaction && attributes.key?(:deductible_use_percentage) &&
        comparable_percentage(attributes[:deductible_use_percentage]) != transaction.deductible_use_percentage
      if activity_entity_changed || activity_category_changed || activity_tax_category_changed || activity_deductible_use_changed
        account = transaction.entry&.account
        unless user.family_id == family_id && account && AccountPolicy.new(user, account).permits?(:annotate)
          raise ActivityAllocationNotAuthorized
        end
      end

      saved = update(attributes)
      if saved
        self.tags = tags if tags
        if activity_entity_changed
          transaction.update!(financial_entity: financial_entity)
          transaction.lock_attr!(:financial_entity_id)
        end
        if activity_category_changed
          transaction.update!(category: category)
          transaction.lock_attr!(:category_id)
        end
        transaction.update!(tax_category_code: tax_category_code) if activity_tax_category_changed
        transaction.update!(deductible_use_percentage: deductible_use_percentage) if activity_deductible_use_changed
      end
      saved
    end
  end

  def match_to_transaction!(transaction, user:, only_if_unclaimed: false)
    with_lock do
      transaction.lock!
      next false if only_if_unclaimed && transaction.receipts.where.not(id: id).exists?

      account = transaction.entry&.account
      unless user.family_id == family_id && account&.family_id == family_id &&
          AccountPolicy.new(user, account).permits?(:annotate)
        raise ActivityAllocationNotAuthorized
      end
      if financial_entity && transaction.financial_entity && financial_entity_id != transaction.financial_entity_id
        raise EntityConflict
      end
      if category && transaction.category_id && category_id != transaction.category_id && transaction.locked?(:category_id)
        raise CategoryConflict
      end
      if tax_category_code && transaction.tax_category_code && tax_category_code != transaction.tax_category_code
        raise TaxCategoryConflict
      end
      if deductible_use_percentage && transaction.deductible_use_percentage &&
          deductible_use_percentage != transaction.deductible_use_percentage
        raise DeductibleUseConflict
      end
      if property_account_id && transaction.property_account_id && property_account_id != transaction.property_account_id
        raise PropertyConflict
      end

      if financial_entity && !transaction.financial_entity
        transaction.update!(financial_entity: financial_entity)
        transaction.lock_attr!(:financial_entity_id)
      end
      if category
        transaction.update!(category: category) if transaction.category_id != category_id
        transaction.lock_attr!(:category_id)
      end
      transaction.update!(tax_category_code: tax_category_code) if tax_category_code && !transaction.tax_category_code
      transaction.update!(deductible_use_percentage: deductible_use_percentage) if deductible_use_percentage && !transaction.deductible_use_percentage
      new_tags = family.tags.where(id: tag_ids).where.not(id: transaction.tag_ids).to_a
      if new_tags.any?
        transaction.tags << new_tags
        transaction.lock_attr!(:tag_ids)
        transaction.entry.mark_user_modified!
      end
      update!(matched_transaction: transaction,
        property_account: property_account || transaction.property_account)
    end
  end

  private

    def comparable_percentage(value)
      return nil if value.blank?

      BigDecimal(value.to_s)
    rescue ArgumentError
      value
    end

    def normalize_amount_currency
      self.amount_currency = amount_currency.to_s.strip.upcase
    end

    def normalize_tax_category_code
      self.tax_category_code = tax_category_code.presence
    end

    def normalize_supplier_abn
      self.supplier_abn = AustralianBusinessNumber.normalize(supplier_abn)
    end

    def supplier_abn_has_valid_checksum
      errors.add(:supplier_abn, :invalid) if supplier_abn.present? && !AustralianBusinessNumber.valid?(supplier_abn)
    end

    def amount_currency_is_supported
      errors.add(:amount_currency, :invalid) unless Money::Currency.new(amount_currency).iso_code == amount_currency
    rescue Money::Currency::UnknownCurrencyError, ArgumentError
      errors.add(:amount_currency, :invalid)
    end

    def gst_does_not_exceed_aud_total
      return unless gst_shown_amount_aud && recorded_amount && amount_currency == "AUD"

      errors.add(:gst_shown_amount_aud, :less_than_or_equal_to, count: recorded_amount) if gst_shown_amount_aud > recorded_amount
    end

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
      errors.add(:category, :invalid) if category && category.family_id != family_id
      errors.add(:property_account, :invalid) if property_account &&
        (property_account.family_id != family_id || property_account.accountable_type != "Property")
      return unless matched_transaction

      errors.add(:matched_transaction, :invalid) if matched_transaction.entry&.account&.family_id != family_id
      errors.add(:property_account, :invalid) if property_account_id && matched_transaction.property_account_id &&
        property_account_id != matched_transaction.property_account_id
    end

    def tags_belong_to_family
      errors.add(:tags, :invalid) if tags.any? { |tag| tag.family_id != family_id }
    end
end
