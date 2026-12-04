# frozen_string_literal: true

require "test_helper"
require Rails.root.join("db/migrate/20261204045136_split_project_worker_limits")

# UC-1.7 (docs/design/worker-priorities.md §10): a project's one number becomes
# a guarantee and a maximum of the same value, so nothing changes on the day of
# the deploy.
class SplitProjectWorkerLimitsTest < ActiveSupport::TestCase
  setup do
    @user = create(:user, :with_company)
    @company = @user.companies.first
    @project = create(:project, owner: @user, company: @company)
  end

  teardown { SessionConcurrencyLimit.reset_column_information }

  test "a project's limit from before becomes a guarantee and a maximum of the same number, marked for review" do
    SessionConcurrencyLimit.set!(scope: @company, max_sessions: 8)
    SessionConcurrencyLimit.set!(scope: @project, max_sessions: nil, guaranteed_sessions: 2)

    migrate(:down)
    assert_nil row(@project), "a guarantee without a cap has no shape before the split"
    connection.execute(<<~SQL.squish)
      INSERT INTO session_concurrency_limits (scope_type, scope_id, project_id, company_id, max_sessions, created_at, updated_at)
      VALUES ('Project', #{@project.id}, #{@project.id}, #{@company.id}, 3, NOW(), NOW())
    SQL

    migrate(:up)

    assert_equal [ 3, 3, true ], row(@project).values_at("guaranteed_sessions", "max_sessions", "set_before_split")
    assert_equal [ nil, 8, false ], row(@company, "Company").values_at("guaranteed_sessions", "max_sessions", "set_before_split")
  end

  private

  def migrate(direction)
    migration = SplitProjectWorkerLimits.new
    migration.suppress_messages { migration.migrate(direction) }
    SessionConcurrencyLimit.reset_column_information
  end

  def connection = ActiveRecord::Base.connection

  def row(scope, type = "Project")
    connection.select_one("SELECT * FROM session_concurrency_limits WHERE scope_type = '#{type}' AND scope_id = #{scope.id}")
  end
end
