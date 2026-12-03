# frozen_string_literal: true

module Trackers
  # The trackers the new-session form preselects (docs/design/session-trackers.md §5.1, §9
  # decision 6): the project's primary tracker only, when it is attached. Everything else is a
  # choice, because a session's tracker set is access to external accounts.
  module Defaults
    module_function

    # → project tracker ids
    def ids(project)
      ProjectTracker.for_project(project).attached.where(primary: true).pluck(:id)
    end
  end
end
