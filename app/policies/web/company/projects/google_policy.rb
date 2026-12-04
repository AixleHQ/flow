# frozen_string_literal: true

module Web
  module Company
    module Projects
      # Google Workspace & Cloud (docs/design/google-integration.md §8). Connecting it decides
      # which Google projects may trust this project, so it is the project's owner's or a
      # company admin's.
      class GooglePolicy < Web::Company::ApplicationPolicy
        # Seeing the roles is what attaching them to a step needs, so anyone on the project may.
        def index? = project_accessible?
        def connect? = manage?
        def disconnect? = manage?

        def manage?
          project_writable? && (admin? || project.admin?(current_user))
        end
      end
    end
  end
end
