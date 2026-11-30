# frozen_string_literal: true

require "test_helper"
require Rails.root.join("db/migrate/20261130120000_attach_pull_request_tools_beside_azure_ones")

class AttachPullRequestToolsBesideAzureOnesTest < ActiveSupport::TestCase
  WorkflowLink = AttachPullRequestToolsBesideAzureOnes::MigrationWorkflowLink
  StepLink = AttachPullRequestToolsBesideAzureOnes::MigrationStepLink

  setup do
    Tools::Reconciler.run!
    @workflow = create(:workflow)
  end

  def migrate
    migration = AttachPullRequestToolsBesideAzureOnes.new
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

  test "names exactly the deprecated Azure tools, each replaced by a pull_request_* tool that exists" do
    deprecated = Tools::Registry.definitions.values.select { |d| d.description.start_with?("Deprecated: use pull_request_") }
    assert_equal deprecated.map(&:name).sort, AttachPullRequestToolsBesideAzureOnes::REPLACEMENTS.keys.sort
    assert AttachPullRequestToolsBesideAzureOnes::REPLACEMENTS.values.all? { |name| Tools::Registry.fetch(name) }
  end

  test "a workflow keeps its Azure pull request tools and gets the pull_request_* ones after them" do
    kept = [ code("board_list_tasks"), code("azure_devops_get_pull_request"), code("azure_devops_create_pull_request") ]
    kept.each_with_index { |tool, i| WorkflowLink.create!(workflow_id: @workflow.id, tool_id: tool.id, position: i + 1) }

    migrate

    assert_equal kept.map(&:id) + [ code("pull_request_get").id, code("pull_request_create").id ],
                 WorkflowLink.where(workflow_id: @workflow.id).order(:position).pluck(:tool_id)
  end

  test "two Azure tools with one replacement give a step one more link, also on a second run" do
    step = create(:step, workflow: @workflow)
    StepLink.create!(step_id: step.id, tool_id: code("azure_devops_create_pull_request_thread").id, position: 1)
    StepLink.create!(step_id: step.id, tool_id: code("azure_devops_reply_pull_request_thread").id, position: 2)

    migrate
    migrate

    assert_equal [ code("azure_devops_create_pull_request_thread").id, code("azure_devops_reply_pull_request_thread").id,
                   code("pull_request_add_comment").id ],
                 StepLink.where(step_id: step.id).order(:position).pluck(:tool_id)
  end

  test "a session that is not over gets the replacement beside its tool; a finished one is left as it was" do
    company = create(:company)
    user = create(:user, company: company)
    project = create(:project, company: company, owner: user)
    open, suspended, finished = %w[running suspended finished].map do |state|
      create(:terminal_session, :running, user: user, project: project).tap { |session| session.update_columns(state: state) }
    end
    complete = code("azure_devops_complete_pull_request")
    [ open, suspended, finished ].each { |session| attach_to_session(session, complete) }

    migrate

    merge = code("pull_request_merge").id
    assert_equal [ complete.id, merge ].sort, session_tool_ids(open).sort
    assert_equal [ complete.id, merge ].sort, session_tool_ids(suspended).sort
    assert_equal [ complete.id ], session_tool_ids(finished)
  end
end
