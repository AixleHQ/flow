# frozen_string_literal: true

module Web
  module Company
    # Settings → Partner (docs/design/agency-partners.md §8.2): read-only, for admins.
    class PartnersPolicy < ApplicationPolicy
      def show? = admin?
    end
  end
end
