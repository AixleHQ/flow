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

      # Only inside a project the member can write to (WorkersController).
      def move_to_top? = !read_only?

      # One's own session, or any of the company's for an admin (Sessions::Suspension.allowed?).
      def suspend? = !read_only?
    end
  end
end
