# frozen_string_literal: true

require "test_helper"

module Admin
  class UsersControllerTest < Admin::ActionControllerTestCase
    setup do
      @user = create(:user, :with_company)
      @super_admin = create(:user, :super_admin)
      sign_in @super_admin
    end

    test "should get index" do
      get :index
      assert_response :success
    end

    test "a format the admin cannot render is refused, not a server error" do
      get :index, format: :json

      assert_response :not_acceptable
    end

    test "should get new" do
      get :new
      assert_response :success
    end

    test "should create user" do
      company = create(:company, email_domain: "testcompany.com")

      assert_difference("User.count") do
        post :create, params: {
          user: {
            email: "newuser@testcompany.com",
            name: "New User",
            password: "password123",
            password_confirmation: "password123",
            company_id: company.id,
            role: "employee"
          }
        }
      end

      assert_redirected_to admin_user_path(User.last)
    end

    test "should show user" do
      get :show, params: { id: @user.id }
      assert_response :success
    end

    test "should get edit" do
      get :edit, params: { id: @user.id }
      assert_response :success
    end

    test "should update user" do
      patch :update, params: {
        id: @user.id,
        user: {
          name: "Updated Name"
        }
      }

      assert_redirected_to admin_user_path(@user)
    end

    test "opens the platform dashboard to a user, which nobody has until then" do
      assert_equal false, @user.dashboard_viewer # rubocop:disable Minitest/RefuteFalse

      patch :update, params: { id: @user.id, user: { dashboard_viewer: "1" } }

      assert_redirected_to admin_user_path(@user)
      assert @user.reload.dashboard_viewer
    end

    test "should soft delete user" do
      # Soft delete: the row is kept (count unchanged) but marked deleted.
      assert_no_difference("User.count") do
        delete :destroy, params: { id: @user.id }
      end

      assert @user.reload.deleted?
      assert_redirected_to admin_users_path
    end

    test "should soft delete user who has board activities without FK violation" do
      # Regression for the Sentry FK violation on board_activities.actor_id:
      # deleting a user who authored board activities must not raise and must
      # preserve those activities.
      project = create(:project, company: @user.companies.first, owner: @user)
      board = create(:board, project: project)
      activity = BoardActivity.create!(
        board: board, event_type: :task_created, actor: @user, actor_type: :human
      )

      assert_no_difference([ "User.count", "BoardActivity.count" ]) do
        delete :destroy, params: { id: @user.id }
      end

      assert @user.reload.deleted?
      assert_equal @user.id, activity.reload.actor_id
      assert_redirected_to admin_users_path
    end

    test "destroy refuses a company's only owner and leaves the user undeleted" do
      company = create(:company)
      owner = create(:user, :owner, company: company)
      create(:user, :admin, company: company)

      delete :destroy, params: { id: owner.id }

      assert_redirected_to admin_user_path(owner)
      assert_includes flash[:alert], "Cannot delete #{owner.email}: they are the only owner of \"#{company.name}\""
      assert_nil owner.reload.deleted_at
    end

    test "destroy refuses a company's only admin" do
      company = create(:company)
      admin = create(:user, :admin, company: company)

      delete :destroy, params: { id: admin.id }

      assert_redirected_to admin_user_path(admin)
      assert_includes flash[:alert], "only admin of \"#{company.name}\""
      assert_nil admin.reload.deleted_at
    end

    test "destroy soft-deletes an owner while another live owner remains" do
      company = create(:company)
      owner = create(:user, :owner, company: company)
      create(:user, :owner, company: company)

      delete :destroy, params: { id: owner.id }

      assert_redirected_to admin_users_path
      assert owner.reload.deleted?
    end

    test "destroy refuses an owner whose only co-owner is soft-deleted" do
      company = create(:company)
      owner = create(:user, :owner, company: company)
      create(:user, :owner, company: company).soft_delete!
      create(:user, :admin, company: company)

      delete :destroy, params: { id: owner.id }

      assert_redirected_to admin_user_path(owner)
      assert_includes flash[:alert], "only owner of"
      assert_nil owner.reload.deleted_at
    end

    test "destroy locks the user's companies before checking for another owner" do
      company = create(:company)
      owner = create(:user, :owner, company: company)
      create(:user, :owner, company: company)

      assert_queries_match(/FROM "companies".*FOR UPDATE/m) { delete :destroy, params: { id: owner.id } }
      assert owner.reload.deleted?
    end

    test "admin user show page surfaces the deleted_at attribute" do
      # Review feedback on task 304: the soft-delete worked at the DB level but
      # "there is no deleted at value in the admin panel". The UserDashboard must
      # now expose deleted_at so admins can see which accounts are soft-deleted.
      @user.soft_delete!

      get :show, params: { id: @user.id }

      assert_response :success
      assert_includes @response.body, "Deleted at"
      assert_includes @response.body,
                      @user.reload.deleted_at.strftime("%B %-d, %Y at %l:%M %p")
    end

    test "admin users index renders with a soft-deleted user present" do
      @user.soft_delete!

      get :index

      assert_response :success
      assert_includes @response.body, @user.email
    end

    test "permanent_destroy with matching email removes the users row" do
      target = create(:user, :with_company)
      email = target.email

      assert_difference("User.count", -1) do
        delete :permanent_destroy, params: { id: target.id, confirm_email: email }
      end

      assert_nil User.find_by(id: target.id)
      assert_redirected_to admin_users_path
    end

    test "permanent_destroy with matching email is case-insensitive" do
      target = create(:user, :with_company)

      assert_difference("User.count", -1) do
        delete :permanent_destroy, params: { id: target.id, confirm_email: target.email.upcase }
      end

      assert_nil User.find_by(id: target.id)
    end

    test "permanent_destroy with wrong email does not delete" do
      assert_no_difference("User.count") do
        delete :permanent_destroy, params: { id: @user.id, confirm_email: "wrong@example.com" }
      end

      assert User.exists?(@user.id)
      assert_redirected_to admin_user_path(@user)
    end

    test "permanent_destroy writes an audit record" do
      target = create(:user, :with_company)

      assert_difference("Audit.where(action: 'permanent_delete').count", 1) do
        delete :permanent_destroy, params: { id: target.id, confirm_email: target.email }
      end
    end

    test "restore brings back a soft-deleted user" do
      @user.soft_delete!
      assert @user.reload.deleted?

      post :restore, params: { id: @user.id }

      assert_not @user.reload.deleted?
      assert_redirected_to admin_user_path(@user)
    end

    test "restore refuses a non-deleted user" do
      assert_not @user.deleted?

      post :restore, params: { id: @user.id }

      assert_redirected_to admin_user_path(@user)
      assert_equal "User is not deleted.", flash[:alert]
    end

    test "should impersonate user" do
      post :impersonate, params: { id: @user.id }

      assert_equal @user.id, session[:user_id]
      assert_equal @super_admin.id, session["true_user_id"]
      assert_redirected_to company_projects_path
    end

    test "sign out everywhere ends every session of the user" do
      elsewhere = UserSession.start!(user: @user)

      delete :sign_out_everywhere, params: { id: @user.id }

      assert elsewhere.reload.revoked_at
      assert_redirected_to admin_user_path(@user)
    end

    test "an impersonation is a sign-in of its own that records who started it" do
      post :impersonate, params: { id: @user.id }

      impersonation = UserSession.find(session[:user_session_id])
      assert_equal [ @user, @super_admin ], [ impersonation.user, impersonation.impersonator ]

      post :stop_impersonate, params: { id: @user.id }

      assert impersonation.reload.revoked_at
      assert_equal @super_admin, UserSession.find(session[:user_session_id]).user
    end

    test "should stop impersonating user" do
      # First impersonate
      post :impersonate, params: { id: @user.id }
      assert_equal @user.id, session[:user_id]

      # Then stop impersonating
      post :stop_impersonate, params: { id: @user.id }

      assert_equal @super_admin.id, session[:user_id]
      assert_nil session["true_user_id"]
      assert_redirected_to admin_users_path
    end
  end
end
