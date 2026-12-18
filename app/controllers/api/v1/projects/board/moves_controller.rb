# frozen_string_literal: true

module Api
  module V1
    module Projects
      module Board
        class MovesController < Board::ApplicationController
          # @summary Moves between the project's columns, for the Column map
          def index
            moves = Boards::Moves.new(current_project, days: params[:days])
            render json: { days: moves.days, observed: moves.observed, planned: moves.planned }.deep_transform_keys { |k| k.to_s.camelize(:lower) }
          end
        end
      end
    end
  end
end
