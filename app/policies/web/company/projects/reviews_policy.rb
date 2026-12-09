# frozen_string_literal: true

module Web
  module Company
    module Projects
      # Reviews in Flow (docs/design/interactive-pages.md §6.9): members review signed in.
      class ReviewsPolicy < Web::Company::ApplicationPolicy
        def index? = project_accessible?
        def show? = project_accessible?
        def submit? = project_writable?
        def accept? = project_writable?
        def reopen? = project_writable?
      end
    end
  end
end
