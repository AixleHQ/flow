# frozen_string_literal: true

module Web
  module Company
    # Every member sees what waits and runs; the projects they cannot open show
    # without their details (WorkersController). How projects get workers is
    # the company admins' to change.
    class WorkersPolicy < ApplicationPolicy
      def show?
        true
      end

      def update? = admin?
    end
  end
end
