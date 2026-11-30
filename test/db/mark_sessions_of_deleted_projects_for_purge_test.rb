# frozen_string_literal: true

require "test_helper"
require Rails.root.join("db/migrate/20261130155714_mark_sessions_of_deleted_projects_for_purge")

class MarkSessionsOfDeletedProjectsForPurgeTest < ActiveSupport::TestCase
  test "marks every session with no project except logins, and leaves project sessions alone" do
    company = create(:company)
    user = create(:user, :admin, company: company)
    project = create(:project, company: company, owner: user)
    detached_step = create(:terminal_session, :collected, session_type: "workflow_step", user: user, company: company)
    detached_agent = create(:terminal_session, :agent_session, :collected, user: user, company: company)
    login = create(:terminal_session, :auth_setup, user: user, company: company)
    in_project = create(:terminal_session, :agent_session, :collected, user: user, project: project)

    migration = MarkSessionsOfDeletedProjectsForPurge.new
    migration.suppress_messages { migration.up }

    assert detached_step.reload.purge_requested_at
    assert detached_agent.reload.purge_requested_at
    assert_nil login.reload.purge_requested_at
    assert_nil in_project.reload.purge_requested_at
  end
end
