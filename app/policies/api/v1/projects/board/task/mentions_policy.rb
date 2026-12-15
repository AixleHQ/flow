# frozen_string_literal: true

module Api
  module V1
    module Projects
      module Board
        module Task
          # Which writer may mark a question answered is the mention's own rule (answerable_by?).
          class MentionsPolicy < Web::Company::ApplicationPolicy
            def update? = project_writable?
          end
        end
      end
    end
  end
end
