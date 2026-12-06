# frozen_string_literal: true

module Web
  module Company
    module Projects
      # Pages in Flow (docs/design/interactive-pages.md §6.6): viewers watch, members
      # talk, wake and open the live app, project admins change settings.
      class PagesPolicy < Web::Company::ApplicationPolicy
        def index? = project_accessible?
        def show? = project_accessible?
        def create_message? = project_writable?
        def wake? = project_writable?
        def app? = project_writable?
        def create? = project_writable?
        def update? = project_manager?
        def password? = project_manager?
        def chat? = project_manager?
        def suspend? = project_writable?
        def reset? = project_manager?
        def renew? = project_manager?
        def destroy? = project_manager?

        private

        def project_manager?
          project_writable? && (admin? || project.admin?(current_user))
        end
      end
    end
  end
end
