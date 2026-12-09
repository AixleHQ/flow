# frozen_string_literal: true

module Web
  module Company
    class BillingCancellationsPolicy < ApplicationPolicy
      def create? = client_admin?
      def destroy? = client_admin?
    end
  end
end
