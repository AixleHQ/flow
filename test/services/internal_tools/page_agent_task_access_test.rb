# frozen_string_literal: true

require "test_helper"

module InternalTools
  class PageAgentTaskAccessTest < ActiveSupport::TestCase
    setup do
      @owner = create(:user, :with_company)
      @project = create(:project, company: @owner.companies.first, owner: @owner)
      board = create(:board, project: @project)
      column = create(:board_column, board: board)
      @task = create(:board_task, board: board, board_column: column, title: "Launch plan")
      @other = create(:board_task, board: board, board_column: column)
      @page = create(:page, :published, project: @project, board_task: @task)
      @session = create(:terminal_session, :agent_session, :running, user: @owner, project: @project, mode: "interactive",
                                                                     metadata: { "page_id" => @page.id })
    end

    def call(tool, **params)
      tool.new(params: params, session: TerminalSession.find(@session.id)).execute
    end

    test "with no task access the page's agent can neither read nor comment on its task" do
      assert_equal "This page's settings do not let its agent read its task", call(BoardGetTask)[:stderr]
      assert_equal "This page's settings do not let its agent read its task", call(BoardGetComments)[:stderr]
      assert_equal "This page's settings do not let its agent comment on its task", call(BoardAddComment, body: "Hi")[:stderr]
    end

    test "read access reads the page's own task without a workflow run, and still may not comment" do
      @page.update!(task_access: "read")
      create(:task_comment, board_task: @task, author: @owner, body: "Please add Q3")

      task = JSON.parse(call(BoardGetTask)[:stdout])
      comments = call(BoardGetComments)

      assert_equal [ @task.id, "Launch plan" ], task.values_at("id", "title")
      assert_equal 0, comments[:exit_code], comments[:stderr]
      assert_includes comments[:stdout], "Please add Q3"
      assert_equal "This page's settings do not let its agent comment on its task", call(BoardAddComment, body: "Hi")[:stderr]
    end

    test "comment access posts on the page's own task under the session's user" do
      @page.update!(task_access: "comment")

      result = call(BoardAddComment, body: "Q3 is on the page now", task_number: @task.number)

      assert_equal 0, result[:exit_code], result[:stderr]
      comment = @task.task_comments.last
      assert_equal [ "Q3 is on the page now", @owner, "agent" ], [ comment.body, comment.author, comment.author_type.to_s ]
    end

    test "any other task is out of reach, and a page without a task reaches none" do
      @page.update!(task_access: "comment")

      assert_equal "A page's agent reaches only its page's task, ##{@task.number}",
                   call(BoardGetTask, task_number: @other.number)[:stderr]
      assert_equal "A page's agent reaches only its page's task, ##{@task.number}",
                   call(BoardAddComment, body: "Hi", task_id: @other.id)[:stderr]

      @page.update!(board_task: nil)
      assert_equal "This page belongs to no task", call(BoardGetTask)[:stderr]
      assert_empty @other.task_comments
    end
  end
end
