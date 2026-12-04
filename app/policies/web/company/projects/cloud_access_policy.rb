# frozen_string_literal: true

module Web
  module Company
    module Projects
      # Cloud access (docs/design/cloud-access-integration.md decision 10). Anyone who can write
      # to the project manages it, as its other integrations: what a role may do in a cloud is
      # granted there, by that cloud's admin, not by adding the role here.
      class CloudAccessPolicy < Web::Company::ApplicationPolicy
        # Seeing the roles is what attaching them to a step needs, so anyone on the project may.
        def index? = project_accessible?
        def connect? = manage?
        def disconnect? = manage?
        def manage? = project_writable?
      end
    end
  end
end
