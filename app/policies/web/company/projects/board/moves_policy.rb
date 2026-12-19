# frozen_string_literal: true

module Web
  module Company
    module Projects
      module Board
        class MovesPolicy < Web::Company::ApplicationPolicy
          def index? = project_accessible?
        end
      end
    end
  end
end
