# frozen_string_literal: true

module Web
  module Company
    module Projects
      # Pages in Flow (docs/design/interactive-pages.md §6.6): viewers watch; members who
      # can write in the project make pages, talk, and change any page's settings.
      class PagesPolicy < Web::Company::ApplicationPolicy
        def index? = project_accessible?
        def show? = project_accessible?
        def create_message? = project_writable?
        def wake? = project_writable?
        def app? = project_writable?
        def create? = project_writable?
        def update? = project_writable?
        def password? = project_writable?
        def chat? = project_writable?
        def suspend? = project_writable?
        def reset? = project_writable?
        def renew? = project_writable?
        def destroy? = project_writable?
      end
    end
  end
end
