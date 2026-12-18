# frozen_string_literal: true

module Web
  module Company
    module Projects
      class ColumnMapsPolicy < Web::Company::ApplicationPolicy
        def show? = project_accessible?
      end
    end
  end
end
