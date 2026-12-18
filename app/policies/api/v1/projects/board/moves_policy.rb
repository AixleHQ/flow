# frozen_string_literal: true

module Api
  module V1
    module Projects
      module Board
        class MovesPolicy < Web::Company::Projects::Board::MovesPolicy
          def index? = project_accessible?
        end
      end
    end
  end
end
