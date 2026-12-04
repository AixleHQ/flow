# frozen_string_literal: true

module Web
  module Company
    # Every member sees what waits and runs; the projects they cannot open show
    # without their details (WorkersController).
    class WorkersPolicy < ApplicationPolicy
      def show?
        true
      end
    end
  end
end
