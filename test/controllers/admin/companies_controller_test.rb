# frozen_string_literal: true

require "test_helper"

module Admin
  class CompaniesControllerTest < Admin::ActionControllerTestCase
    setup do
      @company = create(:company)
      @super_admin = create(:user, :super_admin)
      sign_in @super_admin
    end

    test "should get index" do
      get :index
      assert_response :success
    end

    test "should get new" do
      get :new
      assert_response :success
    end

    test "should create company" do
      assert_difference("Company.count") do
        post :create, params: {
          company: attributes_for(:company)
        }
      end

      assert_redirected_to admin_company_path(Company.last)
    end

    test "the feedback channel hears of the company, as made in the admin by this operator" do
      Settings.stubs(:feedback).returns(
        Hashie::Mash.new(slack_bot_token: "xoxb-feedback-bot", slack_channel_id: "C0FEEDBACK")
      )

      post :create, params: { company: attributes_for(:company, name: "Northwind") }

      announcement = enqueued_jobs.select { |job| job[:job] == Feedback::SlackPostJob }.sole
      text = announcement.fetch(:args).first
      assert_includes text, "*🆕 New tenant: Northwind*"
      assert_includes text, "*Source:* Admin\n"
      assert_includes text, "(#{@super_admin.email})"
    end

    test "a company the admin refuses is not announced" do
      Settings.stubs(:feedback).returns(
        Hashie::Mash.new(slack_bot_token: "xoxb-feedback-bot", slack_channel_id: "C0FEEDBACK")
      )

      post :create, params: { company: attributes_for(:company, email_domain: @company.email_domain) }

      assert_no_enqueued_jobs only: Feedback::SlackPostJob
    end

    test "should show company" do
      get :show, params: { id: @company.id }
      assert_response :success
    end

    test "should get edit" do
      get :edit, params: { id: @company.id }
      assert_response :success
    end

    test "should update company" do
      patch :update, params: {
        id: @company.id,
        company: {
          name: generate(:name)
        }
      }

      assert_redirected_to admin_company_path(@company)
    end

    test "should destroy company" do
      assert_difference("Company.count", -1) do
        delete :destroy, params: { id: @company.id }
      end

      assert_redirected_to admin_companies_path
    end

    test "should not create company with duplicate email domain" do
      create(:company, email_domain: "acme.com")

      assert_no_difference "Company.count" do
        post :create, params: {
          company: attributes_for(:company, email_domain: "acme.com")
        }
      end

      assert_response :unprocessable_entity
    end

    test "should update company email domain" do
      new_domain = "updated-domain.com"

      patch :update, params: {
        id: @company.id,
        company: { email_domain: new_domain }
      }

      @company.reload
      assert { @company.email_domain == new_domain }
      assert_redirected_to admin_company_path(@company)
    end

    test "should update company auto_accept_users setting" do
      patch :update, params: {
        id: @company.id,
        company: { auto_accept_users: true }
      }

      @company.reload
      assert { @company.auto_accept_users == true }
      assert_redirected_to admin_company_path(@company)
    end

    test "should update company branding colors" do
      patch :update, params: {
        id: @company.id,
        company: {
          primary_color: "#FF5733",
          secondary_color: "#33FF57"
        }
      }

      @company.reload
      assert { @company.primary_color == "#FF5733" }
      assert { @company.secondary_color == "#33FF57" }
      assert_redirected_to admin_company_path(@company)
    end

    test "should update company state via state_event" do
      patch :update, params: {
        id: @company.id,
        company: { state_event: "suspend" }
      }

      @company.reload
      assert { @company.suspended? }
      assert_redirected_to admin_company_path(@company)
    end

    test "marking a company for deletion says when it goes, and that its owners were told" do
      travel_to Time.zone.parse("2026-12-17 10:00") do
        patch :update, params: { id: @company.id, company: { state_event: "schedule_deletion" } }
      end

      assert_equal "pending_deletion", @company.reload.state
      assert_match(/is pending deletion: .* deleted on June 17, 2027\. Its owners were emailed/, flash[:notice])
    end

    test "a company that ever paid is not marked for deletion, and the form says why" do
      @company.update_columns(first_paid_at: 1.month.ago)

      patch :update, params: { id: @company.id, company: { state_event: "schedule_deletion" } }

      assert_response :unprocessable_entity
      assert_includes response.body, "kept as a canceled customer"
      assert_equal "active", @company.reload.state
    end

    test "an operator sets who the account is to us" do
      patch :update, params: { id: @company.id, company: { account_segment: "partner" } }

      assert_equal "partner", @company.reload.account_segment
    end

    test "should destroy company and cascade delete memberships but keep users" do
      company_with_users = create(:company)
      create_list(:user, 3, :employee, company: company_with_users)

      # Users are global identities now — destroying a company removes its
      # memberships, never the user rows themselves.
      assert_difference("Company.count", -1) do
        assert_difference("CompanyMembership.count", -3) do
          assert_no_difference("User.count") do
            delete :destroy, params: { id: company_with_users.id }
          end
        end
      end

      assert_redirected_to admin_companies_path
    end

    test "non-super-admin cannot access companies index" do
      sign_out
      regular_user = create(:user, :with_company)
      sign_in regular_user

      get :index

      assert_response :redirect
    end

    test "non-super-admin cannot create company" do
      sign_out
      admin_user = create(:user, :admin, :with_company)
      sign_in admin_user

      assert_no_difference "Company.count" do
        post :create, params: {
          company: attributes_for(:company)
        }
      end

      assert_response :redirect
    end

    test "non-super-admin cannot update company" do
      sign_out
      admin_user = create(:user, :admin, :with_company)
      sign_in admin_user

      original_name = @company.name

      patch :update, params: {
        id: @company.id,
        company: { name: "Hacked Name" }
      }

      @company.reload
      assert { @company.name == original_name }
      assert_response :redirect
    end

    test "non-super-admin cannot destroy company" do
      sign_out
      admin_user = create(:user, :admin, :with_company)
      sign_in admin_user

      assert_no_difference "Company.count" do
        delete :destroy, params: { id: @company.id }
      end

      assert_response :redirect
    end
  end
end
