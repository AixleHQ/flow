# frozen_string_literal: true

require "test_helper"

# Marking a question a comment asked as answered: the person asked or the asker may; anyone
# else on the project may not, and a viewer changes nothing through the API.
class Api::V1::Projects::Board::Task::MentionsTest < ActionDispatch::IntegrationTest
  include AuthorizationMatrix

  setup do
    setup_project_authz_personas
    board = create(:board, project: @project)
    @task = create(:board_task, board: board, board_column: create(:board_column, board: board))
    comment = @task.task_comments.create!(body: "@[C](user:#{@collaborator.id}) ok?", author: @owner, author_type: :human)
    @mention = comment.mentions.create!(user: @collaborator)
  end

  teardown { teardown_authz }

  test "the person asked marks it answered" do
    sign_in_as(@collaborator)
    patch api_v1_project_task_mention_path(@project, @task, @mention), as: :json

    assert_response :success
    assert @mention.reload.answered?
    assert_equal @collaborator, @mention.resolved_by
    assert_equal @collaborator.name, response.parsed_body["resolvedByName"]
  end

  test "the asker may mark it answered" do
    sign_in_as(@owner)
    patch api_v1_project_task_mention_path(@project, @task, @mention), as: :json

    assert_response :success
    assert @mention.reload.answered?
  end

  test "someone else on the project may not" do
    other = create_member(:employee)
    @project.add_collaborator(other)
    [ other, @viewer ].each do |user|
      sign_in_as(user)
      patch api_v1_project_task_mention_path(@project, @task, @mention), as: :json

      assert_response :forbidden
    end
    assert_not @mention.reload.answered?
  end

  test "someone who cannot open the project gets nothing" do
    sign_in_as(@stranger)
    patch api_v1_project_task_mention_path(@project, @task, @mention), as: :json

    assert_response :not_found
    assert_not @mention.reload.answered?
  end
end
