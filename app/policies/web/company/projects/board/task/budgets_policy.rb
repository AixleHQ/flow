# frozen_string_literal: true

module Web
  module Company
    module Projects
      module Board
        module Task
          class BudgetsPolicy < Web::Company::ApplicationPolicy
            def show? = project_accessible?
            def update? = project_writable?
          end
        end
      end
    end
  end
end
