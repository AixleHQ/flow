# frozen_string_literal: true

# The tracker_* tools work only with the trackers of the session's set
# (docs/design/session-trackers.md §3). Tests that exercise a tool rather than the set attach the
# trackers their project has, the way a workflow that lists them would.
module SessionTrackersTestHelper
  # Sets the session's trackers: the given ones, else every tracker of its project.
  def attach_trackers(session, *trackers)
    trackers = ProjectTracker.for_project(session.project).order(:id).to_a if trackers.empty?
    session.trackers = trackers.flatten
    session
  end
end
