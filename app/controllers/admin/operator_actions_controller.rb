# frozen_string_literal: true

module Admin
  # The operator trail, filtered by the form above the list (operator, company,
  # days, text). Administrate's own search box would send its text alone and drop
  # the other filters, so the text field is part of the form instead.
  class OperatorActionsController < Admin::ApplicationController
    helper_method :trail_filters, :trail_operators, :trail_companies

    def scoped_resource
      super.filtered(**trail_filters.slice(:operator_id, :company_id), from: day(trail_filters[:from]), to: day(trail_filters[:to]))
    end

    def show_search_bar? = false

    def default_sorting_attribute
      :id
    end

    def default_sorting_direction
      :desc
    end

    private

    def trail_filters
      @trail_filters ||= params.permit(:operator_id, :company_id, :from, :to, :search).to_h.symbolize_keys
    end

    # Everyone who holds operator access now, and anyone the trail already names.
    def trail_operators
      User.operators.or(User.where(id: OperatorAction.select(:operator_id))).order(:email)
    end

    def trail_companies
      Company.where(id: OperatorAction.select(:company_id)).order(:name)
    end

    def day(text)
      Date.iso8601(text) if text.present?
    rescue Date::Error
      nil
    end
  end
end
