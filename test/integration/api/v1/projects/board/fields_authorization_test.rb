# frozen_string_literal: true

require "test_helper"

class Api::V1::Projects::Board::FieldsAuthorizationTest < ActionDispatch::IntegrationTest
  include AuthorizationMatrix

  setup do
    setup_project_authz_personas
    @board = create(:board, project: @project)
    @field = @project.board_fields.create!(label: "Start date", field_type: "date")
  end

  teardown { teardown_authz }

  test "index is a project read" do
    assert_project_read(transport: :api) { get api_v1_project_fields_path(@project) }
  end

  test "create is a project write" do
    assert_project_write(transport: :api) do |role|
      post api_v1_project_fields_path(@project),
           params: { board_field: { label: "Hours #{role}", field_type: "number" } }, as: :json
    end
  end

  test "update is a project write" do
    assert_project_write(transport: :api) do
      patch api_v1_project_field_path(@project, @field), params: { board_field: { label: "Starts" } }, as: :json
    end
  end

  test "reorder is a project write" do
    assert_project_write(transport: :api) do
      patch reorder_api_v1_project_fields_path(@project), params: { field_ids: [ @field.id ] }, as: :json
    end
  end

  test "destroy is a project write" do
    assert_project_write(transport: :api) do
      delete api_v1_project_field_path(@project, @project.board_fields.create!(label: "Temp #{SecureRandom.hex(3)}",
                                                                             field_type: "text"))
    end
  end
end
