class TaxCategory
  # Stable evidence categories. The return-year-specific ATO labels can be
  # mapped later without changing what the family recorded at purchase time.
  GROUPS = {
    individual_income: %w[employment_income government_payments super_income_stream super_lump_sum interest_income dividend_income employee_share_scheme partnership_income rental_income capital_gains trust_distribution foreign_income other_income],
    individual_deduction: %w[work_car work_travel work_clothing work_self_education work_home_office work_phone_internet work_tools_equipment work_memberships other_work interest_deduction dividend_deduction gifts tax_affairs personal_super_contribution other_deduction],
    sole_trader: %w[business_sales business_stock business_contractors business_super business_bad_debts business_lease business_rent business_interest business_depreciation business_vehicle business_repairs business_marketing business_insurance business_utilities business_other],
    rental_expense: %w[rental_interest rental_rates rental_agent_fees rental_repairs rental_insurance rental_body_corporate rental_water rental_borrowing rental_depreciation rental_capital_works rental_other],
    specialist_review: %w[trust_review smsf_review low_value_pool_review capital_cost private]
  }.freeze
  CODES = GROUPS.values.flatten.freeze

  def self.valid?(code)
    code.nil? || CODES.include?(code)
  end

  def self.label(code)
    I18n.t("sure_family.tax.categories.#{code}") if CODES.include?(code)
  end

  def self.option_groups
    GROUPS.map do |group, codes|
      [ I18n.t("sure_family.tax.groups.#{group}"), codes.map { |code| [ label(code), code ] } ]
    end
  end
end
