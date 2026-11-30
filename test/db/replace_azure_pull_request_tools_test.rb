# frozen_string_literal: true

require "test_helper"
require Rails.root.join("db/migrate/20261130120000_replace_azure_pull_request_tools")

class ReplaceAzurePullRequestToolsTest < ActiveSupport::TestCase
  WorkflowLink = ReplaceAzurePullRequestTools::MigrationWorkflowLink
  StepLink = ReplaceAzurePullRequestTools::MigrationStepLink

  setup do
    Tools::Reconciler.run!
    template = Tool.code_source.find_by!(name: "pull_request_get")
    @old = ReplaceAzurePullRequestTools::REPLACEMENTS.keys.index_with do |name|
      template.dup.tap { |tool| tool.assign_attributes(name: name) }.tap { |tool| tool.save!(validate: false) }
    end
    @old["azure_devops_vote_pull_request"].update_columns(deleted_at: Time.current)
    @workflow = create(:workflow)
  end

  def migrate
    migration = ReplaceAzurePullRequestTools.new
    migration.suppress_messages { migration.up }
  end

  def code(name) = Tool.code_source.find_by!(name: name)

  def session_tool_ids(session)
    ActiveRecord::Base.connection.select_values("SELECT tool_id FROM session_tools WHERE terminal_session_id = #{session.id}")
                      .map(&:to_i)
  end

  def attach_to_session(session, tool)
    ActiveRecord::Base.connection.execute(
      "INSERT INTO session_tools (terminal_session_id, tool_id) VALUES (#{session.id}, #{tool.id})"
    )
  end

  test "a workflow's Azure pull request tools become the pull_request_* tools after what it already had" do
    kept = code("board_list_tasks")
    [ kept, @old["azure_devops_get_pull_request"], @old["azure_devops_create_pull_request"] ].each_with_index do |tool, i|
      WorkflowLink.create!(workflow_id: @workflow.id, tool_id: tool.id, position: i + 1)
    end

    migrate

    assert_equal [ kept.id, code("pull_request_get").id, code("pull_request_create").id ],
                 WorkflowLink.where(workflow_id: @workflow.id).order(:position).pluck(:tool_id)
  end

  test "two Azure tools with one replacement give a step one link, and a retired row is still replaced" do
    step = create(:step, workflow: @workflow)
    StepLink.create!(step_id: step.id, tool_id: @old["azure_devops_create_pull_request_thread"].id, position: 1)
    StepLink.create!(step_id: step.id, tool_id: @old["azure_devops_reply_pull_request_thread"].id, position: 2)
    StepLink.create!(step_id: step.id, tool_id: @old["azure_devops_vote_pull_request"].id, position: 3)

    migrate
    migrate

    assert_equal [ code("pull_request_add_comment").id, code("pull_request_review").id ],
                 StepLink.where(step_id: step.id).order(:position).pluck(:tool_id)
  end

  test "a session that is not over gets the replacements; a finished one keeps its record" do
    company = create(:company)
    user = create(:user, company: company)
    project = create(:project, company: company, owner: user)
    open, suspended, finished = %w[running suspended finished].map do |state|
      create(:terminal_session, :running, user: user, project: project).tap { |session| session.update_columns(state: state) }
    end
    [ open, suspended, finished ].each { |session| attach_to_session(session, @old["azure_devops_complete_pull_request"]) }

    migrate

    merge = code("pull_request_merge").id
    assert_equal [ merge ], session_tool_ids(open)
    assert_equal [ merge ], session_tool_ids(suspended)
    assert_equal [ @old["azure_devops_complete_pull_request"].id ], session_tool_ids(finished)
  end
end
