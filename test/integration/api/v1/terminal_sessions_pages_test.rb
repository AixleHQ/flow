# frozen_string_literal: true

require "test_helper"

module Api
  module V1
    # A session launched by hand takes pages as inputs (docs/design/interactive-pages.md §6.5).
    class TerminalSessionsPagesTest < ActionDispatch::IntegrationTest
      setup do
        mock_temporal_start
        @company = create(:company)
        @user = create(:user, :employee, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
        create(:agent_credential, user: @user, company: @company, agent_type: "claude_code")
        @project = create(:project, company: @company, owner: @user)
        sign_in_as @user
      end

      test "pages picked to read or edit are attached, edit winning, and only live pages of the project" do
        read = create(:page, project: @project)
        edit = create(:page, project: @project)
        foreign = create(:page)
        off = create(:page, :off, project: @project)

        post api_v1_terminal_sessions_path,
             params: { terminal_session: {
               project_id: @project.id, session_type: "agent_session", agent_type: "claude_code", mode: "interactive",
               page_ids: [ read.id, edit.id, foreign.id ], edit_page_ids: [ edit.id, off.id ]
             } }.to_json,
             headers: { "CONTENT_TYPE" => "application/json", "ACCEPT" => "application/json" }

        assert_response :success
        session = TerminalSession.order(:id).last
        assert_equal({ read.id => "read", edit.id => "edit" }, session.session_pages.pluck(:page_id, :access).to_h)
      end
    end
  end
end
