class PropertyOwnershipPeriod < ApplicationRecord
  belongs_to :family
  belongs_to :property_account, class_name: "Account"
  belongs_to :financial_entity

  before_validation :normalize_source_ref

  validates :share_bps, numericality: { only_integer: true, greater_than: 0, less_than_or_equal_to: 10_000 }
  validates :start_on, presence: true
  validates :source_ref, length: { maximum: 500 }, allow_nil: true
  validate :family_and_owner_are_valid
  validate :end_follows_start
  validate :no_overlapping_period_for_owner
  validate :combined_shares_do_not_exceed_100_percent

  scope :active_on, ->(date) { where("start_on <= :date AND (end_on IS NULL OR end_on >= :date)", date:) }

  def share_percent
    BigDecimal(share_bps.to_s) / 100 if share_bps
  end

  def share_percent=(value)
    text = value.to_s.strip
    self.share_bps = text.match?(/\A\d+(?:\.\d{1,2})?\z/) ? (BigDecimal(text) * 100).to_i : nil
  end

  def covers?(date)
    start_on && start_on <= date && (end_on.nil? || end_on >= date)
  end

  def save_with_account_lock!
    property_account.with_lock { save! }
  end

  def destroy_with_account_lock!
    property_account.with_lock { destroy! }
  end

  def self.total_share_bps_on(periods, date)
    periods.select { |period| period.covers?(date) }.sum(&:share_bps)
  end

  private

    def normalize_source_ref
      self.source_ref = source_ref.to_s.strip.presence
    end

    def family_and_owner_are_valid
      if property_account && (property_account.family_id != family_id || property_account.accountable_type != "Property")
        errors.add(:property_account, :invalid)
      end
      if financial_entity && (financial_entity.family_id != family_id || !FinancialEntity::LEGAL_OWNER_KINDS.include?(financial_entity.kind))
        errors.add(:financial_entity, :invalid)
      end
    end

    def end_follows_start
      errors.add(:end_on, :greater_than_or_equal_to, count: start_on) if start_on && end_on && end_on < start_on
    end

    def other_periods
      self.class.where(property_account_id:).where.not(id: id).to_a
    end

    def no_overlapping_period_for_owner
      return unless property_account_id && financial_entity_id && start_on && (end_on.nil? || end_on >= start_on)

      if other_periods.any? { |period| period.financial_entity_id == financial_entity_id &&
          (period.end_on.nil? || start_on <= period.end_on) && (end_on.nil? || period.start_on <= end_on) }
        errors.add(:base, :invalid, message: "Ownership periods for the same entity cannot overlap")
      end
    end

    def combined_shares_do_not_exceed_100_percent
      return unless property_account_id && start_on && share_bps.is_a?(Integer) && share_bps.between?(1, 10_000)
      return if end_on && end_on < start_on

      periods = other_periods + [ self ]
      if periods.map(&:start_on).uniq.any? { |date| self.class.total_share_bps_on(periods, date) > 10_000 }
        errors.add(:share_bps, :invalid, message: "Ownership shares cannot exceed 100% on any date")
      end
    end
end
