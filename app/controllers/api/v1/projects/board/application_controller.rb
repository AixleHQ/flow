# frozen_string_literal: true

module Api
  module V1
    module Projects
      module Board
        class ApplicationController < Api::V1::Projects::ApplicationController
          private

          def board_resolver
            @board_resolver ||= Boards::Resolver.new(current_project)
          end

          def board_key
            key = params[:board]
            key if key.is_a?(String)
          end

          def required_board
            board_resolver.require!(board_key)
          end
        end
      end
    end
  end
end
