# frozen_string_literal: true

require "test_helper"

class ContextBuilders::PageSessionTest < ActiveSupport::TestCase
  setup do
    @owner = create(:user, :with_company)
    @project = create(:project, company: @owner.companies.first, owner: @owner)
    @board = create(:board, project: @project)
    @task = create(:board_task, board: @board, board_column: create(:board_column, board: @board))
    @step = create(:step, workflow: create(:workflow, scope: @project), name: "Quote", instructions: "Answer pricing questions.")
    @page = create(:page, project: @project, title: "Pricing", brief: "For prospects", setup_step: @step, chat_enabled: true)
    @session = create(:terminal_session, :agent_session, user: @owner, project: @project, mode: "interactive",
                                                         metadata: { "page_id" => @page.id })
  end

  def sections = ContextBuilders::PageSession.new(@session).build.index_by(&:tag)

  test "applies only to a page's agent" do
    assert ContextBuilders::PageSession.new(@session).applicable?
    assert_not ContextBuilders::PageSession.new(create(:terminal_session, :agent_session, user: @owner, project: @project)).applicable?
  end

  test "tells the agent its loop, then its step's instructions and the page's brief" do
    built = sections

    assert_includes built["page_agent_role"].content, %(You are the agent of the page "Pricing")
    assert_includes built["page_agent_role"].content, "/workspace/pages/#{@page.public_id}/messages/"
    assert_includes built["page_step_instructions"].content, "Answer pricing questions."
    assert_includes built["page_brief"].content, "For prospects"
    assert_not built.key?("page_task")
    assert_not built.key?("page_no_step")
  end

  test "tells the agent of a page with no step that it has only the brief and the page's own tools" do
    @page.update!(setup_step: nil)

    built = sections

    assert_not built.key?("page_step_instructions")
    assert_includes built["page_no_step"].content, "no tools beyond the page's own"
    assert_includes built["page_brief"].content, "For prospects"
  end

  test "gives the agent its page's task, as a workflow step gets its run's, with or without board tools" do
    @task.update!(title: "Fix login", description: "Users are logged out after 5 minutes.")
    @page.update!(board_task: @task)

    content = sections["page_task"].content

    assert_includes content, "- **Board:** #{@board.name}"
    assert_includes content, "##{@task.number} Fix login"
    assert_includes content, "Users are logged out after 5 minutes."
    assert_includes content, "no board tools"
  end

  test "tells the agent which board tools reach the task: those its step gives it" do
    @page.update!(board_task: @task)
    @session.tools << Tool.shadow_rows_for_names(%w[board_get_comments board_add_comment])

    assert_includes sections["page_task"].content,
                    "You may read its comments with `board_get_comments` and comment on it with `board_add_comment` " \
                    "on task ##{@task.number}. No other task."
  end

  test "gives an agent that can move the task the columns to move it to" do
    @page.update!(board_task: @task)
    @session.tools << Tool.shadow_rows_for_names(%w[board_move_task])

    content = sections["page_task"].content

    assert_includes content, "You may move it to another column with `board_move_task` on task ##{@task.number}."
    assert_includes content, "- #{@board.label}: #{@task.board_column.name}"
  end

  test "cuts a description longer than the limit and says so" do
    @task.update!(description: "x" * (ContextBuilders::PageSession::DESCRIPTION_LIMIT + 10))
    @page.update!(board_task: @task)

    assert_includes sections["page_task"].content, "(The description is cut here; it goes on.)"
  end

  test "tells the agent the port its App tab shows and how to open it" do
    content = sections["page_live_app"].content

    assert_includes content, "port #{Pages::AppTarget::PORT}"
    assert_includes content, "0.0.0.0"
    assert_includes content, "`app: true`"
  end
end
