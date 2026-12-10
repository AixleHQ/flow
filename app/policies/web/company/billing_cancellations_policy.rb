# frozen_string_literal: true

module Web
  module Company
    class BillingCancellationsPolicy < ApplicationPolicy
      def create? = owner?
      def destroy? = owner?
    end
  end
end
