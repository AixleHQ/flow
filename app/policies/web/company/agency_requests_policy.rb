# frozen_string_literal: true

module Web
  module Company
    # Accepting a partner agency is the client's own admins' decision.
    class AgencyRequestsPolicy < ApplicationPolicy
      def accept? = client_admin?
      def decline? = client_admin?
    end
  end
end
