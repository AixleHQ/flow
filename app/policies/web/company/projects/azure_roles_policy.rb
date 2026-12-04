# frozen_string_literal: true

module Web
  module Company
    module Projects
      # The Azure roles of a project's Cloud access integration: the same people who may connect it.
      class AzureRolesPolicy < Web::Company::Projects::CloudAccessPolicy
        def create? = manage?
        def update? = manage?
        def destroy? = manage?
        def verify? = manage?
      end
    end
  end
end
