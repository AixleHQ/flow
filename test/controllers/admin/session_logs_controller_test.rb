# frozen_string_literal: true

require "test_helper"

module Admin
  class SessionLogsControllerTest < Admin::ActionControllerTestCase
    setup do
      @user = create(:user, :with_company)
      @project = create(:project, company: @user.companies.first, owner: @user)
      @terminal_session = create(:terminal_session, :with_user, :with_project, user: @user, project: @project)
      @session_log = create(:session_log, terminal_session: @terminal_session)
      @super_admin = create(:user, :super_admin)
      sign_in @super_admin
    end

    test "should get index" do
      get :index
      assert_response :success
    end

    test "should show session_log" do
      get :show, params: { id: @session_log.id }
      assert_response :success
    end
  end
end
