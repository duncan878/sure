module FinancialYearSelectable
  private

    def selected_financial_year
      year = if params[:financial_year].present?
        Integer(params[:financial_year], exception: false)
      else
        Date.current.month >= 7 ? Date.current.year : Date.current.year - 1
      end
      raise ActionController::BadRequest, "Invalid financial year" unless year&.between?(1900, 2100)

      year
    end
end
