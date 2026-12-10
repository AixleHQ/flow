# frozen_string_literal: true

module Web
  module Company
    # Admin-only, including the read. Which methods a workspace accepts is a map
    # of its doors: it tells anyone who can see it which one to go at, and it is
    # not information an ordinary member needs. Changing them is the owners':
    # an admin who could would be able to shut the owners out.
    class AuthPoliciesPolicy < ApplicationPolicy
      def index? = client_admin?
      def update? = owner?
    end
  end
end
