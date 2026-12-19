# frozen_string_literal: true

module Api
  module V1
    module Projects
      module MCPServers
        class ToolCatalogsPolicy < Web::Company::ApplicationPolicy
          def show? = project_accessible?
          # Reading the list uses a credential: only someone who can edit a limit asks for it.
          def create? = project_writable?
        end
      end
    end
  end
end
