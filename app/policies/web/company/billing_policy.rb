# frozen_string_literal: true

module Web
  module Company
    # What the workspace pays is its own administrators' business, never a partner
    # agency's (docs/design/agency-partners.md §6.4).
    class BillingPolicy < ApplicationPolicy
      def show? = client_admin?
    end
  end
end
