# frozen_string_literal: true

module Api
  module V1
    module Projects
      module Workflows
        class ModelSuggestionsPolicy < Web::Company::ApplicationPolicy
          # Only someone who can apply a suggestion: it rates the editor's unsaved payload.
          def create? = project_writable?
        end
      end
    end
  end
end
