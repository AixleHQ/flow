# frozen_string_literal: true

module PersonalTools
  # The ids `tracker_ids` / `base_tracker_ids` take (docs/design/session-trackers.md §5.1): the
  # trackers of the project. Nothing secret: no credentials and no URLs.
  class ListTrackers < Base
    tool do
      display_name "List Trackers"
      description "List the task trackers of a project: id, handle, name, provider, external project, whether it is " \
                  "the primary, its access (read_write or read_only) and its status. Attach them with tracker_ids " \
                  "on a step or base_tracker_ids on a workflow; a session gets only the trackers attached to it, " \
                  "and the tracker_* tools work with those. Trackers are connected on the project's Trackers page, " \
                  "not here."
      audience :user
      tags :resources
      read_only
      param :project_id, type: :integer, description: "Project id.", required: true
    end

    def execute
      project = find_project!
      authorize!(project, :show?, policy: Web::Company::Projects::WorkflowsPolicy, project: project)
      rows = TenantScope.owned(ProjectTracker, project: project).order(:id)
      success(project_id: project.id, trackers: rows.map { |tracker| view(tracker) })
    end

    private

    def view(tracker)
      { id: tracker.id, handle: tracker.handle, name: tracker.name, provider: tracker.provider.to_s,
        external_project: tracker.external_scope_id, primary: tracker.primary, access: tracker.access.to_s,
        status: tracker.status.to_s }
    end
  end
end
